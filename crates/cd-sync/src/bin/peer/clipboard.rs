use super::Output;
use cd_sync::{clipboard, NetworkNode};
use serde::Deserialize;
use serde_json::json;
use std::io::{self, BufRead, IsTerminal, Read};
use std::net::SocketAddr;
use std::time::Duration;
use tokio::sync::{mpsc, oneshot};

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Grant {
    allow_once: String,
    #[serde(default)]
    previous: String,
    text: Option<String>,
}

pub(super) fn private_pipes(out: Output) -> bool {
    out.events && !io::stdin().is_terminal() && !io::stdout().is_terminal()
}

// Exactly one grant, then an OS write result on receive. Pipe EOF cancels
// a pending listener. Reject invalid input without echoing parser diagnostics.
fn commands() -> (mpsc::Receiver<String>, oneshot::Receiver<()>) {
    let (closed, eof) = oneshot::channel();
    let (tx, rx) = mpsc::channel(2);
    std::thread::spawn(move || {
        let mut input = io::stdin().lock();
        loop {
            let mut line = String::new();
            if input.by_ref().take(32 * 1024).read_line(&mut line).is_err()
                || !line.ends_with('\n')
                || tx.blocking_send(line).is_err()
            {
                break;
            }
        }
        let _ = closed.send(());
    });
    (rx, eof)
}

pub(super) async fn run(
    out: Output,
    node: &NetworkNode,
    address: SocketAddr,
    fingerprint: &str,
    listening: bool,
) -> Result<(), &'static str> {
    let (mut input, mut eof) = commands();
    let denied = "one-time clipboard authorization required";
    let grant: Grant =
        serde_json::from_str(&input.recv().await.ok_or(denied)?).map_err(|_| denied)?;
    if grant.allow_once != fingerprint || listening == grant.text.is_some() {
        return Err(denied);
    }
    let failure = "clipboard peer unavailable or untrusted";
    let session = tokio::select! {
        _ = &mut eof => return Err(denied),
        connection = async {
            if listening { node.accept_trusted().await }
            else { node.connect_trusted(address,fingerprint).await }
        } => connection.map_err(|_|failure)?,
    };
    if session.peer_fingerprint != fingerprint {
        session.connection.close(1u32.into(), b"unexpected peer");
        return Err(failure);
    }
    let transfer = async {
        if let Some(text) = grant.text {
            clipboard::send(node, &session, text, &grant.previous).await
        } else {
            clipboard::receive(node, &session, &grant.previous, |text| async move {
                out.event(json!({"event":"clipboard_apply","fingerprint":fingerprint,"text":text}));
                input
                    .recv()
                    .await
                    .is_some_and(|line| line.trim() == "applied")
            })
            .await
        }
    };
    let digest = tokio::select! {
        _ = eof => return Err(denied),
        result = transfer => result?,
    };
    out.event(json!({"event":"clipboard_done","fingerprint":fingerprint,"digest":digest}));
    Ok(())
}

pub(super) const WINDOW: Duration = Duration::from_secs(60);

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct SyncGrant {
    allow_sync: String,
    both: bool,
}

pub(super) async fn sync(
    out: Output,
    node: &NetworkNode,
    address: SocketAddr,
    fingerprint: &str,
    host: bool,
) -> Result<(), &'static str> {
    use clipboard::sync::Notice;
    let (mut input, eof) = commands();
    let denied = "temporary clipboard authorization required";
    let grant: SyncGrant =
        serde_json::from_str(&input.recv().await.ok_or(denied)?).map_err(|_| denied)?;
    if grant.allow_sync != fingerprint {
        return Err(denied);
    }
    let work = async {
        let session = if host {
            node.accept_trusted().await
        } else {
            node.connect_trusted(address, fingerprint).await
        }
        .map_err(|_| "clipboard peer unavailable or untrusted")?;
        if session.peer_fingerprint != fingerprint {
            return Err(denied);
        }
        clipboard::sync::run(node,&session,host,grant.both,input,|notice|{
            let event=match notice {
                Notice::Ready=>json!({"event":"sync_ready","fingerprint":fingerprint}),
                Notice::Apply{serial,text}=>json!({"event":"sync_apply","fingerprint":fingerprint,"serial":serial,"text":text}),
                Notice::Receipt(applied)=>json!({"event":"sync_receipt","fingerprint":fingerprint,"applied":applied}),
                Notice::Filtered=>json!({"event":"sync_skipped","fingerprint":fingerprint}),
            };
            out.event(event);
        }).await
    };
    tokio::select! {_=eof=>Ok(()),result=work=>result}
}
