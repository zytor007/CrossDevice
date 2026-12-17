//! Ordered 1 MiB blocks. The durable range is always [0, offset). Only private
//! profile data survives interruption. The inbox never contains a checkpoint.
use super::*;
use cd_proto::collaboration::ResumeOffer;
use std::fs::{self, OpenOptions};
use std::io::{Read, Write};
use tokio::io::AsyncSeekExt;

pub const BLOCK: u64 = 1024 * 1024;
pub(super) const EXPIRY: Duration = Duration::from_secs(7 * 86400);
const CHANGED: &str = "source changed since interruption; discard the task or use another name";

fn root(profile: &Path) -> io::Result<PathBuf> {
    private_dir(profile.join("resume-v1"))
}

pub(super) fn private_dir(dir: PathBuf) -> io::Result<PathBuf> {
    let builder = &mut fs::DirBuilder::new();
    #[cfg(unix)]
    std::os::unix::fs::DirBuilderExt::mode(builder, 0o700);
    if let Err(e) = builder.create(&dir) {
        if e.kind() != io::ErrorKind::AlreadyExists {
            return Err(e);
        }
    }
    let meta = dir.symlink_metadata()?;
    if !meta.is_dir() {
        return Err(io::Error::other("unsafe transfer directory"));
    }
    #[cfg(unix)]
    if std::os::unix::fs::MetadataExt::mode(&meta) & 0o077 != 0 {
        return Err(io::Error::other("transfer directory must be private"));
    }
    Ok(dir)
}

fn locked(path: &Path, create: bool) -> io::Result<fs::File> {
    if path.symlink_metadata().is_ok_and(|m| !m.is_file()) {
        return Err(io::Error::other("unsafe checkpoint"));
    }
    let mut opts = OpenOptions::new();
    opts.read(true).write(true).create(create);
    #[cfg(unix)]
    std::os::unix::fs::OpenOptionsExt::mode(&mut opts, 0o600);
    let file = opts.open(path)?;
    let meta = file.metadata()?;
    if !meta.is_file() {
        return Err(io::Error::other("invalid checkpoint"));
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        if meta.nlink() != 1 || meta.mode() & 0o077 != 0 {
            return Err(io::Error::other("checkpoint must be private"));
        }
    }
    file.try_lock()
        .map_err(|_| io::Error::other("transfer already active"))?;
    Ok(file)
}

pub(super) fn key(parts: &[&[u8]]) -> String {
    let mut hash = blake3::Hasher::new();
    for part in parts {
        hash.update(&(part.len() as u64).to_le_bytes());
        hash.update(part);
    }
    hash.finalize().to_hex().to_string()
}

fn valid(id: &str) -> bool {
    id.len() == 68
        && (id.starts_with("out-") || id.starts_with("inc-"))
        && id.as_bytes()[4..].iter().all(u8::is_ascii_hexdigit)
}

/// Only exact local checkpoint ids can be discarded. Never accept a path.
pub fn discard(profile: &Path, id: &str) -> io::Result<()> {
    discard_if_current(profile, id, None)
}

fn revision(meta: &fs::Metadata) -> io::Result<String> {
    let ns = meta
        .modified()?
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap_or_default()
        .as_nanos();
    Ok(format!("{:x}-{ns:x}", meta.len()))
}

/// A desktop confirmation must still describe the file under the exclusive lock.
pub fn discard_if_current(profile: &Path, id: &str, expected: Option<&str>) -> io::Result<()> {
    if !valid(id) {
        return Err(io::Error::other("invalid transfer id"));
    }
    let path = root(profile)?.join(id);
    let guard = locked(&path, false)?;
    if let Some(value) = expected {
        if revision(&guard.metadata()?)? != value {
            return Err(io::Error::other("checkpoint changed; refresh the list"));
        }
    }
    fs::remove_file(path)
}

pub struct Checkpoint {
    pub id: String,
    pub bytes: u64,
    pub revision: String,
}
pub fn pending(profile: &Path) -> io::Result<Vec<Checkpoint>> {
    let mut items = Vec::new();
    for entry in fs::read_dir(root(profile)?)? {
        let entry = entry?;
        let id = entry.file_name().to_string_lossy().into_owned();
        if !valid(&id) || !entry.file_type()?.is_file() {
            continue;
        }
        let meta = match entry.metadata() {
            Ok(m) => m,
            Err(e) if e.kind() == io::ErrorKind::NotFound => continue,
            Err(e) => return Err(e),
        };
        let revision = revision(&meta)?;
        // A process killed while hashing can only leave an empty reservation.
        // Never list it as resumable or unlink an active or replaced task.
        if id.starts_with("out-") && meta.len() == 0 {
            let _ = discard_if_current(profile, &id, Some(&revision));
            continue;
        }
        if meta.modified()?.elapsed().unwrap_or_default() >= EXPIRY
            && discard_if_current(profile, &id, Some(&revision)).is_ok()
        {
            continue;
        }
        items.push(Checkpoint {
            id,
            bytes: meta.len(),
            revision,
        });
    }
    Ok(items)
}

// Created after acquiring the task lock, so cancellation drops this first.
// An existing digest always belongs to the previous attempt and must survive.
struct Reservation<'a>(Option<&'a Path>);

impl Drop for Reservation<'_> {
    fn drop(&mut self) {
        if let Some(path) = self.0 {
            let _ = fs::remove_file(path);
        }
    }
}

pub struct Source {
    pub(super) offer: ResumeOffer,
    pub(super) bytes: u64,
    path: PathBuf,
    pub(super) retry: bool,
    // New, sub-block offers have no resumable data. A failed connection
    // must not pin the file to its current contents.
    pub(super) retain: bool,
    _lock: fs::File,
}

impl Drop for Source {
    fn drop(&mut self) {
        if !self.retain {
            let _ = fs::remove_file(&self.path);
        }
    }
}

impl Source {
    /// Hash before connecting. The peer never waits for a multi-GiB source scan.
    pub async fn prepare(
        profile: &Path,
        peer: &str,
        path: &Path,
        name: &str,
    ) -> Result<Option<Self>> {
        Self::prepare_with_progress(profile, peer, path, name, |_, _| {}).await
    }

    pub async fn prepare_with_progress(
        profile: &Path,
        peer: &str,
        path: &Path,
        name: &str,
        progress: impl FnMut(u64, u64),
    ) -> Result<Option<Self>> {
        let meta = tokio::fs::metadata(path).await?;
        if !meta.is_file() {
            return Err(TransferError::Invalid("expected a regular file"));
        }
        let bytes = meta.len();
        check_offer(name, bytes)?;
        let absolute = std::path::absolute(path)?;
        let id = key(&[
            peer.as_bytes(),
            absolute.as_os_str().as_encoded_bytes(),
            name.as_bytes(),
        ]);
        let state = root(profile)?.join(format!("out-{id}"));
        let mut guard = locked(&state, true)?;
        let mut old = Vec::new();
        Read::by_ref(&mut guard).take(49).read_to_end(&mut old)?;
        let mut reservation = Reservation(old.is_empty().then_some(state.as_path()));
        let mut file = File::open(path).await?;
        let snapshot = source::Snapshot::capture(&file).await?;
        let mut buf = vec![0; bytes.clamp(1, BLOCK) as usize];
        let mut progress = progress;
        let digest = hash_prefix(&mut file, bytes, &mut buf, |n, total| {
            if bytes >= BLOCK {
                progress(n, total);
            }
        })
        .await?
        .finalize();
        if file.read(&mut buf[..1]).await? != 0 {
            return Err(TransferError::Invalid(CHANGED));
        }
        snapshot.verify(path).await?;
        let task = if old.is_empty() {
            let task = rand::random::<[u8; 16]>();
            guard.write_all(&[task.as_slice(), digest.as_bytes()].concat())?;
            guard.sync_all()?;
            task
        } else {
            if old.len() != 48 || &old[16..] != digest.as_bytes() {
                return Err(TransferError::Invalid(CHANGED));
            }
            old[..16].try_into().unwrap()
        };
        reservation.0 = None;
        drop(reservation);
        Ok(Some(Self {
            offer: ResumeOffer {
                task,
                digest: *digest.as_bytes(),
            },
            bytes,
            path: state,
            retry: !old.is_empty(),
            retain: bytes >= BLOCK || !old.is_empty(),
            _lock: guard,
        }))
    }
    pub fn offer(&self) -> &ResumeOffer {
        &self.offer
    }
    pub fn id(&self) -> &str {
        self.path.file_name().unwrap().to_str().unwrap()
    }
    pub(super) fn complete(mut self) {
        self.retain = false;
    }
}

pub(super) async fn hash_prefix(
    file: &mut File,
    mut bytes: u64,
    buf: &mut [u8],
    mut progress: impl FnMut(u64, u64),
) -> Result<blake3::Hasher> {
    let mut hash = blake3::Hasher::new();
    let total = bytes;
    let mut last_report = std::time::Instant::now();
    if bytes != 0 {
        progress(0, total);
    }
    while bytes != 0 {
        let n = bytes.min(buf.len() as u64) as usize;
        file.read_exact(&mut buf[..n]).await?;
        hash.update(&buf[..n]);
        bytes -= n as u64;
        if bytes == 0 || last_report.elapsed() >= Duration::from_millis(150) {
            progress(total - bytes, total);
            last_report = std::time::Instant::now();
        }
    }
    Ok(hash)
}

pub(super) struct Partial {
    file: File,
    path: PathBuf,
    digest: [u8; 32],
    pub offset: u64,
}

impl Partial {
    pub async fn open(
        profile: &Path,
        peer: &str,
        dest: &Path,
        offer: &ResumeOffer,
        bytes: u64,
    ) -> Result<Self> {
        let target = std::path::absolute(dest)?;
        let id = key(&[
            peer.as_bytes(),
            target.as_os_str().as_encoded_bytes(),
            &offer.task,
            &offer.digest,
            &bytes.to_le_bytes(),
        ]);
        let path = root(profile)?.join(format!("inc-{id}"));
        let file = File::from_std(locked(&path, true)?);
        let len = file.metadata().await?.len();
        if len > bytes {
            return Err(TransferError::Invalid("invalid checkpoint length"));
        }
        // A crash during write_all may leave the tail of a block on disk.
        let offset = len / BLOCK * BLOCK;
        if let Err(err) = space::check(
            dest.parent().unwrap(),
            bytes,
            Some((path.parent().unwrap(), offset)),
        ) {
            // Do not leave a new empty reservation after early rejection.
            if len == 0 {
                let _ = fs::remove_file(&path);
            }
            return Err(err);
        }
        file.set_len(offset).await?;
        Ok(Self {
            file,
            path,
            digest: offer.digest,
            offset,
        })
    }

    pub async fn receive(
        &mut self,
        send: &mut SendStream,
        recv: &mut RecvStream,
        bytes: u64,
        trusted: impl Fn() -> bool,
        mut progress: impl FnMut(u64),
    ) -> Result<()> {
        let mut buf = vec![0; BLOCK as usize];
        let prefix = *hash_prefix(&mut self.file, self.offset, &mut buf, |_, _| {})
            .await?
            .finalize()
            .as_bytes();
        if !trusted() {
            return Err(TransferError::Invalid("peer trust was revoked"));
        }
        timeout(
            IDLE,
            write_frame(
                send,
                &FileReply::ResumeV1 {
                    offset: self.offset,
                    prefix,
                },
            ),
        )
        .await??;
        progress(self.offset);
        let mut report = std::time::Instant::now();
        while self.offset < bytes {
            let n = (bytes - self.offset).min(BLOCK) as usize;
            let mut block = [0; 32];
            timeout(IDLE, recv.read_exact(&mut block))
                .await?
                .map_err(TransportError::from)?;
            timeout(IDLE, recv.read_exact(&mut buf[..n]))
                .await?
                .map_err(TransportError::from)?;
            if blake3::hash(&buf[..n]).as_bytes() != &block {
                return Err(TransferError::Invalid("block checksum mismatch"));
            }
            if !trusted() {
                return Err(TransferError::Invalid("peer trust was revoked"));
            }
            self.file.write_all(&buf[..n]).await?;
            self.file.flush().await?;
            self.offset += n as u64;
            if self.offset == BLOCK {
                self.file.sync_data().await?;
                timeout(IDLE, write_frame(send, &FileReply::FirstBlockStored)).await??;
            }
            if self.offset == BLOCK
                || self.offset == bytes
                || report.elapsed() >= Duration::from_millis(150)
            {
                progress(self.offset);
                report = std::time::Instant::now();
            }
        }
        let mut digest = [0; 32];
        timeout(IDLE, recv.read_exact(&mut digest))
            .await?
            .map_err(TransportError::from)?;
        if self.digest != digest
            || timeout(IDLE, recv.read(&mut buf[..1]))
                .await?
                .map_err(TransportError::from)?
                .is_some()
        {
            return Err(TransferError::Invalid("file checksum mismatch"));
        }
        Ok(())
    }

    pub async fn commit(
        mut self,
        dest: &Path,
        receipt: Option<&receipt::Receipt>,
        trusted: impl Fn() -> bool,
    ) -> Result<()> {
        space::check(dest.parent().unwrap(), self.offset, None)?;
        self.file.rewind().await?;
        let temp = NamedTempFile::new_in(dest.parent().unwrap())?;
        let mut output = File::from_std(temp.as_file().try_clone()?);
        let mut buf = vec![0; BLOCK as usize];
        let mut hash = blake3::Hasher::new();
        while self.offset > 0 {
            let n = self.offset.min(BLOCK) as usize;
            self.file.read_exact(&mut buf[..n]).await?;
            hash.update(&buf[..n]);
            output.write_all(&buf[..n]).await?;
            self.offset -= n as u64;
        }
        if hash.finalize().as_bytes() != &self.digest {
            return Err(TransferError::Invalid("file checksum mismatch"));
        }
        output.flush().await?;
        output.sync_all().await?;
        drop(output);
        receipt::publish(temp, dest, receipt, trusted)?;
        let _ = fs::remove_file(&self.path);
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn interrupted_source_scan_hides_only_empty_outgoing_reservations() {
        let profile = tempfile::tempdir().unwrap();
        let path = root(profile.path())
            .unwrap()
            .join(format!("out-{}", "a".repeat(64)));
        let guard = locked(&path, true).unwrap();
        assert!(pending(profile.path()).unwrap().is_empty());
        assert!(path.exists(), "must keep active lock");
        drop(guard);
        assert!(pending(profile.path()).unwrap().is_empty());
        assert!(!path.exists());
    }

    #[tokio::test]
    async fn cancelling_hash_keeps_prior_digest_only() {
        let profile = tempfile::tempdir().unwrap();
        let source = profile.path().join("fixture");
        fs::File::create(&source)
            .unwrap()
            .set_len(4 * BLOCK)
            .unwrap();
        for retry in [false, true] {
            let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
            {
                let prepare = Source::prepare_with_progress(
                    profile.path(),
                    "test-peer",
                    &source,
                    "file",
                    |n, _| {
                        if n == 0 {
                            tx.send(()).unwrap();
                        }
                    },
                );
                tokio::pin!(prepare);
                tokio::select! {
                    biased;
                    _ = rx.recv() => {},
                    _ = &mut prepare => panic!("scan completed before cancellation"),
                }
            }
            let root = root(profile.path()).unwrap();
            assert_eq!(fs::read_dir(root).unwrap().count(), usize::from(retry));
            let ready = Source::prepare(profile.path(), "test-peer", &source, "file")
                .await
                .unwrap()
                .unwrap();
            if retry {
                ready.complete();
            }
        }
        assert!(pending(profile.path()).unwrap().is_empty());
    }

    #[test]
    fn stale_confirmation_must_not_discard_resumed_bytes() {
        let profile = tempfile::tempdir().unwrap();
        let id = format!("inc-{}", "a".repeat(64));
        let path = root(profile.path()).unwrap().join(&id);
        let mut file = locked(&path, true).unwrap();
        let before = pending(profile.path()).unwrap().remove(0);
        assert!(discard_if_current(profile.path(), &id, Some(&before.revision)).is_err());
        file.write_all(b"append").unwrap();
        drop(file);
        assert!(discard_if_current(profile.path(), &id, Some(&before.revision)).is_err());
        let now = pending(profile.path()).unwrap().remove(0);
        assert_eq!(now.bytes, 6);
        discard_if_current(profile.path(), &id, Some(&now.revision)).unwrap();
        assert!(!path.exists());
    }

    #[test]
    fn cleanup_preserves_live_recent_unrelated_and_linked_files() {
        let profile = tempfile::tempdir().unwrap();
        let path = root(profile.path()).unwrap();
        let id = format!("inc-{}", "a".repeat(64));
        let checkpoint = path.join(&id);
        let guard = locked(&checkpoint, true).unwrap();
        guard
            .set_modified(std::time::SystemTime::now() - EXPIRY)
            .unwrap();
        assert_eq!(pending(profile.path()).unwrap().len(), 1);
        drop(guard);
        let other = path.join("user.txt");
        fs::write(&other, b"keep").unwrap();
        #[cfg(unix)]
        {
            let link = format!("inc-{}", "b".repeat(64));
            std::os::unix::fs::symlink(&other, path.join(&link)).unwrap();
            assert!(discard(profile.path(), &link).is_err());
        }
        assert!(pending(profile.path()).unwrap().is_empty());
        assert!(!checkpoint.exists());
        let recent = locked(&checkpoint, true).unwrap();
        drop(recent);
        assert_eq!(pending(profile.path()).unwrap().len(), 1);
        discard(profile.path(), &id).unwrap();
        assert_eq!(fs::read(other).unwrap(), b"keep");
    }
}
