//! A retry may confirm an existing file only with independent evidence from
//! this receiver. Never use the inbox as a general-purpose digest oracle.
use super::*;
use cd_proto::collaboration::ResumeOffer;
use std::fs;
use std::io::Write;

pub(super) const DIR: &str = "receipts-v1";

pub(super) struct Receipt {
    path: PathBuf,
    pub offer: ResumeOffer,
}

#[cfg(unix)]
fn identity(file: &fs::File) -> io::Result<String> {
    use std::os::unix::fs::MetadataExt;
    let meta = file.metadata()?;
    if !meta.is_file() || meta.nlink() != 1 {
        return Err(io::Error::other("not a single regular file"));
    }
    Ok(format!(
        "{}-{}-{}-{}-{}-{}",
        meta.dev(),
        meta.ino(),
        meta.mtime(),
        meta.mtime_nsec(),
        meta.ctime(),
        meta.ctime_nsec()
    ))
}

#[cfg(windows)]
fn identity(file: &fs::File) -> io::Result<String> {
    use std::os::windows::io::AsRawHandle;
    use windows_sys::Win32::Storage::FileSystem::{
        GetFileInformationByHandle, BY_HANDLE_FILE_INFORMATION, FILE_ATTRIBUTE_REPARSE_POINT,
    };
    let mut info = BY_HANDLE_FILE_INFORMATION::default();
    // SAFETY: file owns the handle and info is writable for the entire call.
    if unsafe { GetFileInformationByHandle(file.as_raw_handle(), &mut info) } == 0 {
        return Err(io::Error::last_os_error());
    }
    if info.nNumberOfLinks != 1 || info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT != 0 {
        return Err(io::Error::other("not a single regular file"));
    }
    Ok(format!(
        "{}-{}-{}-{}-{}",
        info.dwVolumeSerialNumber,
        info.nFileIndexHigh,
        info.nFileIndexLow,
        info.ftCreationTime.dwHighDateTime,
        info.ftCreationTime.dwLowDateTime
    ))
}

#[cfg(not(any(unix, windows)))]
fn identity(_: &fs::File) -> io::Result<String> {
    Err(io::Error::other("file identity not available"))
}

impl Receipt {
    pub fn new(
        profile: &Path,
        peer: &str,
        dest: &Path,
        bytes: u64,
        offer: ResumeOffer,
    ) -> io::Result<Self> {
        let target = std::path::absolute(dest)?;
        let id = resume::key(&[
            peer.as_bytes(),
            target.as_os_str().as_encoded_bytes(),
            &bytes.to_le_bytes(),
            &offer.task,
            &offer.digest,
        ]);
        let dir = resume::private_dir(profile.join(DIR))?;
        Ok(Self {
            path: dir.join(id),
            offer,
        })
    }

    fn remember(&self, file: &fs::File) -> io::Result<()> {
        let mut temp = NamedTempFile::new_in(self.path.parent().unwrap())?;
        temp.write_all(identity(file)?.as_bytes())?;
        temp.as_file().sync_all()?;
        temp.persist_noclobber(&self.path).map_err(|e| e.error)?;
        Ok(())
    }

    pub fn valid(&self) -> bool {
        self.path.symlink_metadata().is_ok_and(|meta| {
            meta.is_file()
                && meta.len() > 0
                && meta.len() <= 128
                && meta
                    .modified()
                    .and_then(|t| t.elapsed().map_err(io::Error::other))
                    .is_ok_and(|age| age < resume::EXPIRY)
        })
    }

    pub async fn matches(&self, dest: &Path, bytes: u64) -> Result<bool> {
        if !self.valid() {
            return Ok(false);
        }
        let expected = fs::read_to_string(&self.path)?;
        let check = || -> io::Result<fs::File> {
            let meta = dest.symlink_metadata()?;
            if !meta.is_file() || meta.len() != bytes {
                return Err(io::Error::other("destination changed"));
            }
            let file = fs::File::open(dest)?;
            if identity(&file)? != expected {
                return Err(io::Error::other("destination replaced"));
            }
            Ok(file)
        };
        let mut file = File::from_std(check()?);
        let mut buf = vec![0; bytes.clamp(1, resume::BLOCK) as usize];
        let hash = resume::hash_prefix(&mut file, bytes, &mut buf, |_, _| {}).await?;
        Ok(hash.finalize().as_bytes() == &self.offer.digest
            && file.read(&mut buf[..1]).await? == 0
            && check().is_ok())
    }
}

pub(super) fn publish(
    temp: NamedTempFile,
    dest: &Path,
    receipt: Option<&Receipt>,
    trusted: impl Fn() -> bool,
) -> Result<()> {
    if !trusted() {
        return Err(TransferError::Invalid("peer trust was revoked"));
    }
    let file = temp.persist_noclobber(dest).map_err(|e| e.error)?;
    // A crash or unwritable cache can only disable recovery. Never certify
    // a pre-existing file, or report failure after an actual commit.
    if let Some(receipt) = receipt {
        let _ = receipt.remember(&file);
    }
    Ok(())
}

// Bound the private cache without scanning an ever-growing list on every send.
// Each listener prunes at startup and periodically while it serves.
pub(super) fn prune(profile: &Path) {
    let Ok(dir) = resume::private_dir(profile.join(DIR)) else {
        return;
    };
    let Ok(entries) = fs::read_dir(dir) else {
        return;
    };
    let mut recent = Vec::new();
    for entry in entries.flatten() {
        let name = entry.file_name();
        let id = name.to_string_lossy();
        if id.len() != 64
            || !id.as_bytes().iter().all(u8::is_ascii_hexdigit)
            || !entry.file_type().is_ok_and(|t| t.is_file())
        {
            continue;
        }
        let Ok(time) = entry.metadata().and_then(|m| m.modified()) else {
            continue;
        };
        if time.elapsed().is_ok_and(|age| age >= resume::EXPIRY) {
            let _ = fs::remove_file(entry.path());
        } else {
            recent.push((time, entry.path()));
        }
    }
    if recent.len() > 4096 {
        recent.sort_unstable();
        for (_, path) in recent.iter().take(recent.len() - 4096) {
            let _ = fs::remove_file(path);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn receipts_are_specific_private_and_expire_without_touching_the_inbox() {
        let dir = tempfile::tempdir().unwrap();
        let dest = dir.path().join("copy");
        let make = |peer: &str, task| {
            Receipt::new(
                dir.path(),
                peer,
                &dest,
                3,
                ResumeOffer {
                    task: [task; 16],
                    digest: *blake3::hash(b"abc").as_bytes(),
                },
            )
            .unwrap()
        };
        let receipt = make("one", 1);
        let mut temp = NamedTempFile::new_in(dir.path()).unwrap();
        temp.write_all(b"abc").unwrap();
        publish(temp, &dest, Some(&receipt), || true).unwrap();
        assert!(receipt.matches(&dest, 3).await.unwrap());
        assert!(!make("two", 1).matches(&dest, 3).await.unwrap());
        assert!(!make("one", 2).matches(&dest, 3).await.unwrap());
        let file = fs::File::options().write(true).open(&receipt.path).unwrap();
        file.set_modified(std::time::SystemTime::now() - resume::EXPIRY - Duration::from_secs(1))
            .unwrap();
        drop(file);
        assert!(!receipt.matches(&dest, 3).await.unwrap());
        prune(dir.path());
        assert!(!receipt.path.exists());
        fs::write(&receipt.path, [0; 129]).unwrap();
        assert!(!receipt.matches(&dest, 3).await.unwrap());
        assert_eq!(fs::read(&dest).unwrap(), b"abc");
    }
}
