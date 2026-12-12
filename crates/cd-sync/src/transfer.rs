//! One authenticated file per stream. An inbox entry becomes visible only after verification.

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
    // Apply the same basename rules on both platforms, including Windows device names.
    let stem = name
        .split('.')
        .next()
        .unwrap_or("")
        .trim_end()
        .to_ascii_uppercase();
    let numbered_device = ["COM", "LPT"].iter().any(|prefix| {
        stem.strip_prefix(prefix).is_some_and(|n| {
            matches!(
                n,
                "1" | "2" | "3" | "4" | "5" | "6" | "7" | "8" | "9" | "¹" | "²" | "³"
            )
        })
    });
    if name.is_empty()
        || name.len() > 255
        || name.ends_with(['.', ' '])
        || name.contains(['/', '\\', ':', '*', '?', '"', '<', '>', '|'])
        || name.chars().any(char::is_control)
        || matches!(
            stem.as_str(),
            "CON" | "PRN" | "AUX" | "NUL" | "CONIN$" | "CONOUT$"
        )
        || numbered_device
    {
        return Err(TransferError::Invalid("invalid file name"));
    }
    if bytes > MAX_FILE_BYTES {
        return Err(TransferError::Invalid("file exceeds the 4 GiB limit"));
    }
    Ok(())
}

async fn expect_reply(recv: &mut RecvStream, ready: bool) -> Result<()> {
    match timeout(IDLE, read_frame::<FileReply>(recv)).await?? {
        FileReply::Ready if ready => Ok(()),
        FileReply::Saved if !ready => Ok(()),
        FileReply::Rejected(reason) => Err(TransferError::Rejected(reason)),
        _ => Err(TransferError::Invalid("unexpected transfer reply")),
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
    mut progress: impl FnMut(u64, u64),
) -> Result<u64> {
    if !tokio::fs::metadata(path).await?.is_file() {
        return Err(TransferError::Invalid("expected a regular file"));
    }
    let mut file = File::open(path).await?;
    let meta = file.metadata().await?;
    let bytes = meta.len();
    check_offer(name, bytes)?;
    let (mut send, mut recv) = timeout(IDLE, session.connection.open_bi())
        .await?
        .map_err(TransportError::from)?;
    timeout(
        IDLE,
        write_frame(
            &mut send,
            &FileRequest::Offer {
                version: COLLAB_VERSION,
                name: name.to_owned(),
                bytes,
            },
        ),
    )
    .await??;
    expect_reply(&mut recv, true).await?;
    progress(0, bytes);
    let mut last_report = std::time::Instant::now();
    let mut hasher = blake3::Hasher::new();
    let mut buf = vec![0; CHUNK];
    let mut remaining = bytes;
    while remaining > 0 {
        let limit = remaining.min(CHUNK as u64) as usize;
        let n = file.read(&mut buf[..limit]).await?;
        if n == 0 {
            return Err(TransferError::Invalid("source file shrank during transfer"));
        }
        hasher.update(&buf[..n]);
        timeout(IDLE, send.write_all(&buf[..n]))
            .await?
            .map_err(TransportError::from)?;
        remaining -= n as u64;
        if remaining == 0 || last_report.elapsed() >= Duration::from_millis(150) {
            progress(bytes - remaining, bytes);
            last_report = std::time::Instant::now();
        }
    }
    if file.read(&mut buf[..1]).await? != 0 {
        return Err(TransferError::Invalid("source file grew during transfer"));
    }
    timeout(IDLE, send.write_all(hasher.finalize().as_bytes()))
        .await?
        .map_err(TransportError::from)?;
    send.finish().map_err(TransportError::from)?;
    expect_reply(&mut recv, false).await?;
    Ok(bytes)
}

async fn store_file(
    send: &mut SendStream,
    recv: &mut RecvStream,
    inbox: &Path,
    still_trusted: impl Fn() -> bool,
    mut progress: impl FnMut(&Path, u64, u64),
) -> Result<(PathBuf, u64)> {
    let FileRequest::Offer {
        version,
        name,
        bytes,
    } = timeout(IDLE, read_frame(recv)).await??;
    if version != COLLAB_VERSION {
        return Err(TransferError::Invalid("unsupported file protocol version"));
    }
    check_offer(&name, bytes)?;
    let dest = inbox.join(name);
    if tokio::fs::try_exists(&dest).await? {
        return Err(TransferError::Invalid("file already exists"));
    }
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
    if hasher.finalize().as_bytes() != &digest {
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
    if !still_trusted() {
        return Err(TransferError::Invalid("peer trust was revoked"));
    }
    temp.persist_noclobber(&dest).map_err(|e| e.error)?;
    Ok((dest, bytes))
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
    receive_stream(node, session, inbox, streams, |_, _, _| {}).await
}

async fn receive_stream(
    node: &NetworkNode,
    session: &TrustedConnection,
    inbox: &Path,
    (mut send, mut recv): (SendStream, RecvStream),
    progress: impl FnMut(&Path, u64, u64),
) -> Result<(PathBuf, u64)> {
    let result = store_file(
        &mut send,
        &mut recv,
        inbox,
        || node.is_peer_trusted(&session.peer_fingerprint),
        progress,
    )
    .await;
    let reply = match &result {
        Ok(_) => FileReply::Saved,
        Err(TransferError::Invalid(reason)) => FileReply::Rejected((*reason).into()),
        Err(_) => FileReply::Rejected("could not receive the file".into()),
    };
    if timeout(IDLE, write_frame(&mut send, &reply))
        .await
        .is_ok_and(|r| r.is_ok())
    {
        let _ = send.finish();
    }
    result
}

#[cfg(test)]
mod tests {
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
