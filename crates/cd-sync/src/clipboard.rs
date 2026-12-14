//! Explicit one-shot text transfer. No watcher, persistent history, or fallback to files.
//! Keep all diagnostics independent of the value, including malformed frames.

use crate::{NetworkNode, TrustedConnection};
use cd_proto::collaboration::{ClipboardFrame as Frame, COLLAB_VERSION};
use cd_transport::quic::{read_frame, write_frame};
use std::future::Future;
use std::time::Duration;

pub const MAX_TEXT: u32 = 4096;
type Result<T> = std::result::Result<T, &'static str>;
const FAILED: &str = "clipboard connection failed";
const DENIED: &str = "clipboard permission denied";
const PROTOCOL: &str = "clipboard text capability declined or incompatible";
const REPEAT: &str = "recent clipboard duplicate";

/// This hash is used only in the private workspace pipe for a short-lived echo guard.
fn check(text: &str, previous: &str) -> Result<String> {
    if text.trim().is_empty() || text.len() > MAX_TEXT as usize {
        return Err("clipboard text must be 1 to 4096 UTF-8 bytes");
    }
    if text
        .chars()
        .any(|c| c.is_control() && !matches!(c, '\r' | '\n' | '\t'))
    {
        return Err("unsupported clipboard text");
    }
    let compact: String = text.chars().filter(|c| !c.is_whitespace()).collect();
    let folded = compact.to_ascii_lowercase();
    if (4..=8).contains(&compact.len()) && compact.bytes().all(|b| b.is_ascii_digit())
        || [
            "privatekey-----",
            "password=",
            "password:",
            "密码：",
            "密码:",
            "验证码",
            "authorization:",
            "bearer",
            "api_key=",
            "apikey=",
            "secret=",
            "token=",
            "otpauth://",
            "recoveryphrase",
            "seedphrase",
        ]
        .iter()
        .any(|marker| folded.contains(marker))
    {
        return Err("potentially sensitive clipboard text");
    }
    // Normalize line endings for the echo guard only. Preserve the actual text.
    let hash = blake3::hash(text.replace("\r\n", "\n").as_bytes())
        .to_hex()
        .to_string();
    if hash == previous {
        return Err(REPEAT);
    }
    Ok(hash)
}

fn trusted(node: &NetworkNode, session: &TrustedConnection) -> Result<()> {
    if node.is_peer_trusted(&session.peer_fingerprint) {
        Ok(())
    } else {
        Err(DENIED)
    }
}

pub async fn send(
    node: &NetworkNode,
    session: &TrustedConnection,
    text: String,
    previous: &str,
) -> Result<String> {
    let hash = check(&text, previous)?;
    trusted(node, session)?;
    let bytes = text.len() as u32;
    let (mut tx, mut rx) = session.connection.open_bi().await.map_err(|_| FAILED)?;
    write_frame(
        &mut tx,
        &Frame::TextOffer {
            version: COLLAB_VERSION,
            bytes,
        },
    )
    .await
    .map_err(|_| FAILED)?;
    match read_frame::<Frame>(&mut rx).await.map_err(|_| PROTOCOL)? {
        Frame::TextReady {
            version: COLLAB_VERSION,
            max_bytes,
        } if bytes <= max_bytes => {}
        _ => return Err(PROTOCOL),
    }
    trusted(node, session)?;
    write_frame(&mut tx, &Frame::Text(text))
        .await
        .map_err(|_| FAILED)?;
    tx.finish().map_err(|_| FAILED)?;
    if !matches!(
        read_frame::<Frame>(&mut rx).await.map_err(|_| FAILED)?,
        Frame::Applied
    ) {
        return Err("clipboard was not applied");
    }
    session.connection.close(0u32.into(), b"clipboard complete");
    Ok(hash)
}

/// The local workspace must acknowledge the OS write before the sender sees success.
pub async fn receive<F, A>(
    node: &NetworkNode,
    session: &TrustedConnection,
    previous: &str,
    apply: F,
) -> Result<String>
where
    F: FnOnce(String) -> A,
    A: Future<Output = bool>,
{
    trusted(node, session)?;
    let (mut tx, mut rx) = session.connection.accept_bi().await.map_err(|_| FAILED)?;
    let bytes = match read_frame::<Frame>(&mut rx).await.map_err(|_| PROTOCOL)? {
        Frame::TextOffer {
            version: COLLAB_VERSION,
            bytes: bytes @ 1..=MAX_TEXT,
        } => bytes,
        _ => return Err(PROTOCOL),
    };
    write_frame(
        &mut tx,
        &Frame::TextReady {
            version: COLLAB_VERSION,
            max_bytes: MAX_TEXT,
        },
    )
    .await
    .map_err(|_| FAILED)?;
    let result = async {
        let Frame::Text(text) = read_frame::<Frame>(&mut rx).await.map_err(|_| FAILED)? else {
            return Err(PROTOCOL);
        };
        if text.len() != bytes as usize
            || !rx.read_to_end(0).await.map_err(|_| PROTOCOL)?.is_empty()
        {
            return Err(PROTOCOL);
        }
        let hash = check(&text, previous)?;
        trusted(node, session)?;
        if !apply(text).await {
            return Err("clipboard write declined");
        }
        Ok(hash)
    }
    .await;
    let reply = if result.is_ok() {
        Frame::Applied
    } else {
        Frame::Declined
    };
    write_frame(&mut tx, &reply).await.map_err(|_| FAILED)?;
    tx.finish().map_err(|_| FAILED)?;
    let _ = tokio::time::timeout(Duration::from_secs(2), session.connection.closed()).await;
    result
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn filters_size_controls_sensitive_text_and_recent_echoes() {
        for s in [
            "",
            "   ",
            "\0",
            "密码：example",
            "123 456",
            "password = test",
            "-----BEGIN PRIVATE KEY-----",
        ] {
            assert!(check(s, "").is_err());
        }
        assert!(check(&"🦀".repeat(1024), "").is_ok());
        assert!(check(&"🦀".repeat(1025), "").is_err());
        let tag = check("hello\n世界", "").unwrap();
        assert_eq!(check("hello\r\n世界", &tag).unwrap_err(), REPEAT);
        assert!(check("hello!\n世界", &tag).is_ok());
    }
}

/// Short-lived, two-sided opt-in only. A host accepts incoming text. An
/// initiator can send. The reverse path needs a second grant on both devices.
pub mod sync;
