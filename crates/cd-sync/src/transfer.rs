//! One authenticated file per stream. An inbox entry becomes visible only after verification.

mod receipt;
pub mod resume;
mod source;
mod space;

use crate::{NetworkNode, TrustedConnection};
use cd_proto::collaboration::{FileReply, FileRequest, COLLAB_VERSION};
use cd_transport::quic::{read_frame, write_frame, TransportError};
use quinn::{RecvStream, SendStream};
use std::io;
use std::path::{Path, PathBuf};
use std::time::Duration;
use tempfile::NamedTempFile;
use tokio::fs::File;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::time::timeout;

const IDLE: Duration = Duration::from_secs(30);
const CHUNK: usize = 64 * 1024;
pub fn prune_receipts(profile: &Path) {
    receipt::prune(profile);
}

pub const MAX_FILE_BYTES: u64 = 4 * 1024 * 1024 * 1024;

#[derive(Debug, thiserror::Error)]
pub enum TransferError {
    #[error(transparent)]
    Transport(#[from] TransportError),
    #[error(transparent)]
    Io(#[from] io::Error),
    #[error("file transfer timed out")]
    Timeout(#[from] tokio::time::error::Elapsed),
    #[error("{0}")]
    Invalid(&'static str),
    #[error("receiver rejected transfer: {0:?}")]
    Rejected(String),
}

type Result<T> = std::result::Result<T, TransferError>;

fn check_offer(name: &str, bytes: u64) -> Result<()> {
    if !cd_files::is_portable_file_name(name) {
        return Err(TransferError::Invalid("invalid file name"));
    }
    if bytes > MAX_FILE_BYTES {
        return Err(TransferError::Invalid("file exceeds the 4 GiB limit"));
    }
    Ok(())
}

// The receiver rereads and verifies a checkpoint, then syncs a new file
// before acknowledging it. Budget one second per 64 MiB for that full pass.
// Keep normal stream I/O, the first block and control liveness independent.
fn verification_budget(bytes: u64) -> Duration {
    IDLE.max(Duration::from_secs(
        bytes.min(MAX_FILE_BYTES).div_ceil(64 * 1024 * 1024),
    ))
}

async fn reply(recv: &mut RecvStream, budget: Duration) -> Result<FileReply> {
    match timeout(budget, read_frame::<FileReply>(recv)).await?? {
        FileReply::Rejected(reason) => Err(TransferError::Rejected(reason)),
        other => Ok(other),
    }
}

pub async fn send_file(session: &TrustedConnection, path: &Path) -> Result<u64> {
    send_file_with_progress(session, path, |_, _| {}).await
}

/// Reports bytes written to the stream. Success still requires the receiver's saved receipt.
pub async fn send_file_with_progress(
    session: &TrustedConnection,
    path: &Path,
    progress: impl FnMut(u64, u64),
) -> Result<u64> {
    let name = path
        .file_name()
        .and_then(|n| n.to_str())
        .ok_or(TransferError::Invalid("expected a UTF-8 file name"))?;
    send_file_as(session, path, name, progress).await
}

/// Change only the offered basename. The receiver still validates it and never
/// overwrites an existing entry. The source stays in place, even on failure.
pub async fn send_file_as(
    session: &TrustedConnection,
    path: &Path,
    name: &str,
    progress: impl FnMut(u64, u64),
) -> Result<u64> {
    send_prepared(session, path, name, None, || true, progress).await
}

pub async fn send_prepared(
    session: &TrustedConnection,
    path: &Path,
    name: &str,
    source: Option<resume::Source>,
    trusted: impl Fn() -> bool,
    progress: impl FnMut(u64, u64),
) -> Result<u64> {
    send_with_verification(session, path, name, source, trusted, |_, _| {}, progress).await
}

/// Checking a checkpoint can take a while. Its bytes are local reads and
/// must not contribute to the transfer rate or imply a successful resume.
pub async fn send_with_verification(
    session: &TrustedConnection,
    path: &Path,
    name: &str,
    source: Option<resume::Source>,
    trusted: impl Fn() -> bool,
    verifying: impl FnMut(u64, u64),
    progress: impl FnMut(u64, u64),
) -> Result<u64> {
    send_with_status(session, path, name, source, trusted, verifying, progress)
        .await
        .map(|s| s.bytes)
}

pub struct Sent {
    pub bytes: u64,
    pub reconfirmed: bool,
}

pub async fn send_with_status(
    session: &TrustedConnection,
    path: &Path,
    name: &str,
    mut source: Option<resume::Source>,
    trusted: impl Fn() -> bool,
    verifying: impl FnMut(u64, u64),
    mut progress: impl FnMut(u64, u64),
) -> Result<Sent> {
    if !tokio::fs::metadata(path).await?.is_file() {
        return Err(TransferError::Invalid("expected a regular file"));
    }
    let mut file = File::open(path).await?;
    let snapshot = source::Snapshot::capture(&file).await?;
    let bytes = snapshot.length;
    check_offer(name, bytes)?;
    if source.as_ref().is_some_and(|s| s.bytes != bytes) {
        return Err(TransferError::Invalid("source changed during transfer"));
    }
    let (mut send, mut recv) = timeout(IDLE, session.connection.open_bi())
        .await?
        .map_err(TransportError::from)?;
    timeout(
        IDLE,
        write_frame(
            &mut send,
            &FileRequest::Offer {
                resume_v1: source
                    .as_ref()
                    .filter(|s| s.bytes >= resume::BLOCK)
                    .map(|s| s.offer.clone()),
                receipt_v1: source.as_ref().map(|s| s.offer.clone()),
                version: COLLAB_VERSION,
                name: name.to_owned(),
                bytes,
            },
        ),
    )
    .await??;
    // A retry can require a full rehash of an already saved original.
    let offer_budget = if source.as_ref().is_some_and(|s| s.retry) {
        verification_budget(bytes)
    } else {
        IDLE
    };
    let (offset, prefix) = match reply(&mut recv, offer_budget).await? {
        FileReply::ReconfirmedV1(proof) => {
            let Some(source) = source.filter(|s| {
                s.retry && s.offer.task == proof.task && s.offer.digest == proof.digest
            }) else {
                return Err(TransferError::Invalid("unexpected recovery receipt"));
            };
            let mut buf = vec![0; bytes.clamp(1, resume::BLOCK) as usize];
            let hash = resume::hash_prefix(&mut file, bytes, &mut buf, verifying).await?;
            if *hash.finalize().as_bytes() != proof.digest || file.read(&mut buf[..1]).await? != 0 {
                return Err(TransferError::Invalid("source changed during transfer"));
            }
            snapshot.verify(path).await?;
            if !trusted() {
                return Err(TransferError::Invalid("peer trust was revoked"));
            }
            progress(bytes, bytes);
            source.complete();
            return Ok(Sent {
                bytes,
                reconfirmed: true,
            });
        }
        FileReply::Ready => (0, None),
        FileReply::ResumeV1 { offset, prefix }
            if bytes >= resume::BLOCK
                && source.is_some()
                && offset <= bytes
                && offset % resume::BLOCK == 0 =>
        {
            (offset, Some(prefix))
        }
        _ => return Err(TransferError::Invalid("unexpected transfer reply")),
    };
    let mut buf = vec![
        0;
        if prefix.is_some() {
            resume::BLOCK as usize
        } else {
            CHUNK
        }
    ];
    let mut hasher = resume::hash_prefix(&mut file, offset, &mut buf, verifying).await?;
    if prefix.is_some_and(|p| hasher.finalize().as_bytes() != &p) {
        return Err(TransferError::Invalid("checkpoint checksum mismatch"));
    }
    progress(offset, bytes);
    let mut last_report = std::time::Instant::now();
    let mut remaining = bytes - offset;
    while remaining > 0 {
        let n = remaining.min(buf.len() as u64) as usize;
        file.read_exact(&mut buf[..n]).await?;
        hasher.update(&buf[..n]);
        if prefix.is_some() {
            if !trusted() {
                return Err(TransferError::Invalid("peer trust was revoked"));
            }
            let digest = blake3::hash(&buf[..n]);
            timeout(IDLE, send.write_all(digest.as_bytes()))
                .await?
                .map_err(TransportError::from)?;
        }
        timeout(IDLE, send.write_all(&buf[..n]))
            .await?
            .map_err(TransportError::from)?;
        remaining -= n as u64;
        if prefix.is_some()
            && bytes - remaining == resume::BLOCK
            && !matches!(reply(&mut recv, IDLE).await?, FileReply::FirstBlockStored)
        {
            return Err(TransferError::Invalid("first block was not confirmed"));
        }
        if remaining == 0
            || bytes - remaining == resume::BLOCK
            || last_report.elapsed() >= Duration::from_millis(150)
        {
            progress(bytes - remaining, bytes);
            last_report = std::time::Instant::now();
        }
    }
    if source
        .as_ref()
        .is_some_and(|s| &s.offer.digest != hasher.finalize().as_bytes())
    {
        return Err(TransferError::Invalid("source changed during transfer"));
    }
    if !trusted() {
        return Err(TransferError::Invalid("peer trust was revoked"));
    }
    if file.read(&mut buf[..1]).await? != 0 {
        return Err(TransferError::Invalid("source file grew during transfer"));
    }
    snapshot.verify(path).await?;
    // Once the final digest can reach the receiver it may have persisted
    // the file, even if this process never sees the acknowledgement.
    if let Some(s) = &mut source {
        s.retain = true;
    }
    timeout(IDLE, send.write_all(hasher.finalize().as_bytes()))
        .await?
        .map_err(TransportError::from)?;
    send.finish().map_err(TransportError::from)?;
    match reply(&mut recv, verification_budget(bytes)).await {
        Ok(FileReply::Saved) => {}
        Err(e @ TransferError::Rejected(_)) => return Err(e),
        _ => {
            return Err(TransferError::Invalid(
                "missing saved receipt; check the receiver inbox before retrying",
            ))
        }
    }
    if let Some(source) = source {
        source.complete();
    }
    Ok(Sent {
        bytes,
        reconfirmed: false,
    })
}

#[derive(Debug)]
pub struct Stored {
    pub path: PathBuf,
    pub bytes: u64,
    pub reconfirmed: bool,
}

struct StoredFile {
    file: Stored,
    response: FileReply,
}

async fn store_file(
    send: &mut SendStream,
    recv: &mut RecvStream,
    inbox: &Path,
    node: &NetworkNode,
    peer: &str,
    mut progress: impl FnMut(&Path, u64, u64),
) -> Result<StoredFile> {
    let still_trusted = || node.is_peer_trusted(peer);
    let FileRequest::Offer {
        resume_v1,
        receipt_v1,
        version,
        name,
        bytes,
    } = timeout(IDLE, read_frame(recv)).await??;
    if version != COLLAB_VERSION {
        return Err(TransferError::Invalid("unsupported file protocol version"));
    }
    check_offer(&name, bytes)?;
    let dest = inbox.join(name);
    let receipt = match (receipt_v1, node.profile()) {
        (Some(offer), Some(profile)) => {
            if resume_v1
                .as_ref()
                .is_some_and(|r| r.task != offer.task || r.digest != offer.digest)
            {
                return Err(TransferError::Invalid("inconsistent transfer identity"));
            }
            receipt::Receipt::new(profile, peer, &dest, bytes, offer).ok()
        }
        _ => None,
    };
    if tokio::fs::try_exists(&dest).await? {
        if let Some(receipt) = receipt {
            if still_trusted()
                && receipt.matches(&dest, bytes).await.unwrap_or(false)
                && still_trusted()
            {
                return Ok(StoredFile {
                    file: Stored {
                        path: dest,
                        bytes,
                        reconfirmed: true,
                    },
                    response: FileReply::ReconfirmedV1(receipt.offer),
                });
            }
        }
        return Err(TransferError::Invalid("file already exists"));
    }
    // A moved or deliberately deleted file must not silently reappear.
    if receipt.as_ref().is_some_and(receipt::Receipt::valid) {
        return Err(TransferError::Invalid(
            "previously saved file moved or removed",
        ));
    }
    let saved = |path| StoredFile {
        file: Stored {
            path,
            bytes,
            reconfirmed: false,
        },
        response: FileReply::Saved,
    };
    if let (Some(offer), Some(profile)) = (resume_v1, node.profile()) {
        if bytes < resume::BLOCK {
            return Err(TransferError::Invalid("invalid resumable file size"));
        }
        let mut partial = resume::Partial::open(profile, peer, &dest, &offer, bytes).await?;
        partial
            .receive(send, recv, bytes, still_trusted, |n| {
                progress(&dest, n, bytes)
            })
            .await?;
        partial
            .commit(&dest, receipt.as_ref(), still_trusted)
            .await?;
        return Ok(saved(dest));
    }
    space::check(inbox, bytes, None)?;
    let temp = NamedTempFile::new_in(inbox)?;
    let mut output = File::from_std(temp.as_file().try_clone()?);
    timeout(IDLE, write_frame(send, &FileReply::Ready)).await??;
    progress(&dest, 0, bytes);
    let mut last_report = std::time::Instant::now();
    let mut hasher = blake3::Hasher::new();
    let mut remaining = bytes;
    let mut buf = vec![0; CHUNK];
    while remaining > 0 {
        let limit = remaining.min(CHUNK as u64) as usize;
        let n = timeout(IDLE, recv.read(&mut buf[..limit]))
            .await?
            .map_err(TransportError::from)?
            .ok_or(TransferError::Invalid("incomplete file body"))?;
        hasher.update(&buf[..n]);
        output.write_all(&buf[..n]).await?;
        remaining -= n as u64;
        if remaining == 0 || last_report.elapsed() >= Duration::from_millis(150) {
            progress(&dest, bytes - remaining, bytes);
            last_report = std::time::Instant::now();
        }
    }
    let mut digest = [0; 32];
    timeout(IDLE, recv.read_exact(&mut digest))
        .await?
        .map_err(TransportError::from)?;
    if hasher.finalize().as_bytes() != &digest
        || receipt.as_ref().is_some_and(|r| r.offer.digest != digest)
    {
        return Err(TransferError::Invalid("file checksum mismatch"));
    }
    if timeout(IDLE, recv.read(&mut buf[..1]))
        .await?
        .map_err(TransportError::from)?
        .is_some()
    {
        return Err(TransferError::Invalid("unexpected trailing file data"));
    }
    output.flush().await?;
    output.sync_all().await?;
    drop(output);
    receipt::publish(temp, &dest, receipt.as_ref(), still_trusted)?;
    Ok(saved(dest))
}

pub async fn receive_file(
    node: &NetworkNode,
    session: &TrustedConnection,
    inbox: &Path,
) -> Result<(PathBuf, u64)> {
    receive_file_with_progress(node, session, inbox, |_, _, _| {}).await
}

/// Bytes here are uncommitted until length, digest, trust and persistence succeed.
pub async fn receive_file_with_progress(
    node: &NetworkNode,
    session: &TrustedConnection,
    inbox: &Path,
    progress: impl FnMut(&Path, u64, u64),
) -> Result<(PathBuf, u64)> {
    let file = receive_with_status(node, session, inbox, progress).await?;
    Ok((file.path, file.bytes))
}

/// A re-confirmation must not create a second desktop notification or activity.
pub async fn receive_with_status(
    node: &NetworkNode,
    session: &TrustedConnection,
    inbox: &Path,
    progress: impl FnMut(&Path, u64, u64),
) -> Result<Stored> {
    let streams = timeout(IDLE, session.connection.accept_bi())
        .await?
        .map_err(TransportError::from)?;
    let result = receive_stream(node, session, inbox, streams, progress).await;
    // Keep a one-shot listener alive until the sender has consumed the final receipt.
    let _ = timeout(Duration::from_secs(2), session.connection.closed()).await;
    result
}

pub(crate) async fn receive_in_session(
    node: &NetworkNode,
    session: &TrustedConnection,
    inbox: Option<&Path>,
) -> Result<(PathBuf, u64)> {
    let Some(inbox) = inbox else {
        return std::future::pending().await;
    };
    let streams = session
        .connection
        .accept_bi()
        .await
        .map_err(TransportError::from)?;
    let stored = receive_stream(node, session, inbox, streams, |_, _, _| {}).await?;
    Ok((stored.path, stored.bytes))
}

async fn receive_stream(
    node: &NetworkNode,
    session: &TrustedConnection,
    inbox: &Path,
    (mut send, mut recv): (SendStream, RecvStream),
    progress: impl FnMut(&Path, u64, u64),
) -> Result<Stored> {
    let result = store_file(
        &mut send,
        &mut recv,
        inbox,
        node,
        &session.peer_fingerprint,
        progress,
    )
    .await;
    let reply = match &result {
        Ok(saved) => saved.response.clone(),
        Err(TransferError::Invalid(reason)) => FileReply::Rejected((*reason).into()),
        Err(TransferError::Io(e))
            if matches!(
                e.kind(),
                io::ErrorKind::StorageFull | io::ErrorKind::QuotaExceeded
            ) =>
        {
            FileReply::Rejected("insufficient disk space".into())
        }
        Err(_) => FileReply::Rejected("could not receive the file".into()),
    };
    if timeout(IDLE, write_frame(&mut send, &reply))
        .await
        .is_ok_and(|r| r.is_ok())
    {
        let _ = send.finish();
    }
    result.map(|s| s.file)
}

#[cfg(test)]
mod tests {
    #[test]
    fn full_file_verification_has_a_bounded_size_budget() {
        assert_eq!(super::verification_budget(0), super::IDLE);
        assert_eq!(super::verification_budget(1 << 30), super::IDLE);
        assert_eq!(super::verification_budget(1 << 32).as_secs(), 64);
        assert_eq!(super::verification_budget(u64::MAX).as_secs(), 64);
    }

    use super::*;
    use crate::{Identity, Store, TransportLayer};

    #[test]
    fn offers_only_admit_single_portable_basenames_and_bounded_sizes() {
        for name in [
            "",
            ".",
            "..",
            "sub/file",
            "x\\y",
            "/root",
            "f:a",
            "COM1.txt",
            "NUL",
            "CONOUT$.log",
            "lpt³.log",
            "end.",
            "end ",
            "f\n",
            "a?b",
        ] {
            assert!(check_offer(name, 0).is_err(), "{name:?}");
        }
        assert!(check_offer("我的笔记 1.txt", MAX_FILE_BYTES).is_ok());
        assert!(check_offer("empty", MAX_FILE_BYTES + 1).is_err());
    }

    #[tokio::test]
    async fn changes_to_already_read_bytes_or_source_path_abort_before_commit() {
        let alice = Identity::generate("Alice");
        let bob = Identity::generate("Bob");
        let (a, b) = (alice.fingerprint(), bob.fingerprint());
        let (sa, sb) = (Store::new(), Store::new());
        sa.add_whitelisted_peer(&b).unwrap();
        sb.add_whitelisted_peer(&a).unwrap();
        let addr = "127.0.0.1:0".parse().unwrap();
        let client = TransportLayer::new(alice)
            .with_store(sa)
            .bind(addr)
            .unwrap();
        let server = TransportLayer::new(bob).with_store(sb).bind(addr).unwrap();
        let (left, right) = tokio::try_join!(
            client.connect_trusted(server.local_addr().unwrap(), &b),
            server.accept_trusted()
        )
        .unwrap();
        let dir = tempfile::tempdir().unwrap();
        let inbox = tempfile::tempdir().unwrap();
        let src = dir.path().join("source");
        for replace in [false, true] {
            std::fs::write(&src, b"original").unwrap();
            let source = resume::Source::prepare(dir.path(), &b, &src, "copy")
                .await
                .unwrap();
            let sending = send_prepared(
                &left,
                &src,
                "copy",
                source,
                || true,
                |n, total| {
                    if n != total {
                        return;
                    }
                    if replace {
                        std::fs::rename(&src, dir.path().join("old")).unwrap();
                    }
                    std::fs::write(&src, b"modified").unwrap();
                    // Exercise coarse timestamp filesystems deterministically.
                    if !replace {
                        std::fs::File::options()
                            .write(true)
                            .open(&src)
                            .unwrap()
                            .set_modified(std::time::SystemTime::now() - Duration::from_secs(10))
                            .unwrap();
                    }
                },
            );
            let (sent, stored) = tokio::join!(
                sending,
                receive_in_session(&server, &right, Some(inbox.path()))
            );
            assert!(
                matches!(
                    sent,
                    Err(TransferError::Invalid("source changed during transfer"))
                ),
                "{sent:?}"
            );
            assert!(stored.is_err());
            assert!(!inbox.path().join("copy").exists());
        }
    }

    #[tokio::test]
    async fn interrupted_corrupt_and_revoked_transfers_leave_an_empty_inbox() {
        let alice = Identity::generate("Alice");
        let bob = Identity::generate("Bob");
        let (a, b) = (alice.fingerprint(), bob.fingerprint());
        let (sa, sb) = (Store::new(), Store::new());
        sa.add_whitelisted_peer(&b).unwrap();
        sb.add_whitelisted_peer(&a).unwrap();
        let addr = "127.0.0.1:0".parse().unwrap();
        let client = TransportLayer::new(alice)
            .with_store(sa)
            .bind(addr)
            .unwrap();
        let server = TransportLayer::new(bob)
            .with_store(sb.clone())
            .bind(addr)
            .unwrap();
        let (left, right) = tokio::try_join!(
            client.connect_trusted(server.local_addr().unwrap(), &b),
            server.accept_trusted()
        )
        .unwrap();
        let dir = tempfile::tempdir().unwrap();
        for (body, digest, revoke) in [
            (&b"x"[..], None, false),
            (&b"xyz"[..], Some([0u8; 32]), false),
            (&b"xyz"[..], Some(*blake3::hash(b"xyz").as_bytes()), true),
        ] {
            let send = async {
                let (mut tx, mut rx) = left.connection.open_bi().await.unwrap();
                write_frame(
                    &mut tx,
                    &FileRequest::Offer {
                        receipt_v1: None,
                        resume_v1: None,
                        version: COLLAB_VERSION,
                        name: "note".into(),
                        bytes: 3,
                    },
                )
                .await
                .unwrap();
                assert!(matches!(
                    read_frame(&mut rx).await.unwrap(),
                    FileReply::Ready
                ));
                if revoke {
                    sb.remove_whitelisted_peer(&a).unwrap();
                }
                tx.write_all(body).await.unwrap();
                if let Some(checksum) = digest {
                    tx.write_all(&checksum).await.unwrap();
                }
                tx.finish().unwrap();
                assert!(matches!(
                    read_frame(&mut rx).await.unwrap(),
                    FileReply::Rejected(_)
                ));
            };
            let (_, result) =
                tokio::join!(send, receive_in_session(&server, &right, Some(dir.path())));
            assert!(result.is_err());
            assert_eq!(dir.path().read_dir().unwrap().count(), 0);
        }
    }
}
