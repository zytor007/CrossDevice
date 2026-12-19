use cd_sync::input::Role;
use cd_sync::transfer::{receive_with_status, resume, send_with_status};
use cd_sync::{PairingPrompt, TransportLayer, TrustedConnection};
use serde_json::json;
use std::error::Error;
use std::io::{self, BufRead, Write};
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr};
use std::path::Path;
use std::time::Duration;

#[path = "peer/clipboard.rs"]
mod clipboard;
#[path = "peer/discovery.rs"]
mod discovery;
#[path = "peer/input.rs"]
mod input;
#[path = "peer/language.rs"]
mod language;
#[path = "peer/output.rs"]
mod output;
use output::Output;

// A force-quit workspace cannot run its normal cleanup. End its listeners and
// drop any uncommitted transfer when the helper has been reparented on macOS or Linux.
async fn workspace_closed(out: Output) {
    #[cfg(unix)]
    if let Some(parent) = std::env::var("CROSSDEVICE_WORKSPACE_PID")
        .ok()
        .filter(|_| out.events)
        .and_then(|value| value.parse::<i32>().ok())
    {
        extern "C" {
            fn getppid() -> i32;
        }
        while unsafe { getppid() } == parent {
            tokio::time::sleep(Duration::from_secs(1)).await;
        }
        return;
    }
    #[cfg(not(unix))]
    let _ = out;
    std::future::pending().await
}

const USAGE: &str = "cd-peer <profile-dir> <device-name> id\n\
cd-peer <profile-dir> <device-name> pair-listen <bind-ip:port>\n\
cd-peer <profile-dir> <device-name> pair <peer-ip:port>\n\
cd-peer <profile-dir> <device-name> listen <bind-ip:port>\n\
cd-peer <profile-dir> <device-name> connect <peer-ip:port> <peer-fingerprint>\n\
cd-peer <profile-dir> <device-name> partials\n\
cd-peer <profile-dir> <device-name> discard <local-checkpoint-id>\n\
cd-peer <profile-dir> <device-name> peers\n\
cd-peer <profile-dir> <device-name> forget <peer-fingerprint>\n\
cd-peer <profile-dir> <device-name> receive|serve <bind-ip:port> <inbox-dir>\n\
cd-peer <profile-dir> <device-name> send <peer-ip:port> <peer-fingerprint> <file> [--as <basename>]\n\
cd-peer <profile-dir> <device-name> control-listen <bind-ip:port> <peer-fingerprint> [--editor <note.txt>] [--inbox <dir>]\n\
cd-peer <profile-dir> <device-name> control <peer-ip:port> <peer-fingerprint> [--pad]";

// A GUI can opt into a pipe lifetime instead of relying on Unix signals.
// Keep a single reader for the pairing answer and EOF (including a GUI crash).
type Answer = tokio::sync::oneshot::Receiver<String>;
enum PipeEnd {
    Closed,
    Quit,
}

fn workspace_pipe(pairing: bool) -> (Answer, tokio::sync::oneshot::Receiver<PipeEnd>) {
    let (answer, wait) = tokio::sync::oneshot::channel();
    let (closed, eof) = tokio::sync::oneshot::channel();
    std::thread::spawn(move || {
        let mut input = io::stdin().lock();
        if pairing {
            let mut line = String::new();
            if matches!(input.read_line(&mut line), Ok(n) if n > 0) {
                let _ = answer.send(line);
            }
        }
        // No further commands are accepted. An extra byte also cancels.
        let _ = input.fill_buf();
        let _ = closed.send(PipeEnd::Closed);
    });
    (wait, eof)
}

async fn approve(prompt: PairingPrompt, out: Output, pipe: Option<Answer>) -> bool {
    out.line(
        json!({"event":"compare", "code":prompt.code, "name":prompt.device_name,
        "fingerprint":prompt.peer_fingerprint, "address":prompt.remote_address}),
        format_args!("COMPARE {} {}", prompt.code, prompt.peer_fingerprint),
    );
    if !out.events {
        eprintln!("{}", language::text("cli.pair"));
    }
    if io::stdout().flush().is_err() {
        return false;
    }
    if let Some(answer) = pipe {
        return answer.await.is_ok_and(|line| line.trim() == prompt.code);
    }
    // A terminal read can outlive the pairing window. It must not hold up runtime shutdown.
    let (answer, wait) = tokio::sync::oneshot::channel();
    std::thread::spawn(move || {
        let mut line = String::new();
        let matched = io::stdin().lock().read_line(&mut line).is_ok() && line.trim() == prompt.code;
        let _ = answer.send(matched);
    });
    wait.await.unwrap_or(false)
}

async fn check_stream(
    session: TrustedConnection,
    client: bool,
    out: Output,
) -> Result<(), Box<dyn Error>> {
    let conn = &session.connection;
    if client {
        let (mut send, mut recv) = conn.open_bi().await?;
        send.write_all(b"ping").await?;
        send.finish()?;
        if recv.read_to_end(4).await? != b"pong" {
            return Err("unexpected reply".into());
        }
        conn.close(0u32.into(), b"probe complete");
    } else {
        let (mut send, mut recv) = conn.accept_bi().await?;
        if recv.read_to_end(4).await? != b"ping" {
            return Err("unexpected request".into());
        }
        send.write_all(b"pong").await?;
        send.finish()?;
        // Keep the server alive until the client has read the reply and closed its connection.
        match conn.closed().await {
            quinn::ConnectionError::ApplicationClosed(_) => {}
            error => return Err(error.into()),
        }
    }
    out.line(
        json!({"event":"connected", "fingerprint":session.peer_fingerprint}),
        format_args!("CONNECTED {}", session.peer_fingerprint),
    );
    Ok(())
}

#[tokio::main(flavor = "multi_thread", worker_threads = 2)]
async fn main() -> std::process::ExitCode {
    let mut args = std::env::args().skip(1).peekable();
    let out = Output {
        events: args.next_if(|arg| arg == "--events").is_some(),
    };
    let mut args: Vec<String> = args.collect();
    language::setup(&mut args);
    match run(args, out).await {
        Ok(()) => std::process::ExitCode::SUCCESS,
        Err(e) => {
            out.error(&e);
            std::process::ExitCode::FAILURE
        }
    }
}

async fn run(args: Vec<String>, out: Output) -> Result<(), Box<dyn Error>> {
    if matches!(args.as_slice(),[flag] if flag=="--version") {
        println!("cd-peer {}", cd_sync::VERSION);
        return Ok(());
    }
    if matches!(args.as_slice(), [help] if help == "--help" || help == "-h") {
        println!(
            "{}\n{}\n{USAGE}\n{}",
            language::text("cli.summary"),
            language::text("cli.usage"),
            language::text("cli.help")
        );
        return Ok(());
    }
    let [directory, name, operation, rest @ ..] = args.as_slice() else {
        return Err(USAGE.into());
    };
    let valid = match operation.as_str() {
        "layout" => out.events && rest.len() == 2,
        "discover" => out.events && rest.is_empty(),
        "id" | "peers" | "partials" => rest.is_empty(),
        "discard" => matches!(rest, [_] | [_, _]),
        "forget" | "pair" | "listen" | "pair-listen" => rest.len() == 1,
        "connect" | "receive" | "serve" => rest.len() == 2,
        "clipboard-send" | "clipboard-listen" | "clipboard-sync" | "clipboard-sync-listen" => {
            rest.len() == 2 && clipboard::private_pipes(out)
        }
        "send" => rest.len() == 3 || matches!(rest, [_, _, _, flag, _] if flag == "--as"),
        "control" | "control-listen" => rest.len() >= 2,
        _ => false,
    };
    if !valid {
        return Err(USAGE.into());
    }
    let input_options = if operation.starts_with("control") {
        input::Options::from_args(operation, &rest[2..]).ok_or(USAGE)?
    } else {
        input::Options::default()
    };
    input_options.check_platform()?;
    let local = TransportLayer::open_profile(Path::new(directory), name)?;
    let id = local.cert_fp();
    out.line(json!({"event":"identity", "fingerprint":id, "name":local.identity.certificate.device_name}),
        format_args!("IDENTITY {id}"));
    if operation == "layout" {
        if !local.is_peer_trusted(&rest[0]) {
            return Err("pair this peer first".into());
        }
        let layout: cd_sync::input::preview::Placement = serde_json::from_str(&rest[1])?;
        let preview = layout.preview().ok_or("invalid display layout")?;
        out.event(json!({"event":"layout","fingerprint":rest[0],"entry":preview.entry,"estimated":preview.estimated,"usable":preview.usable}));
        return Ok(());
    }
    if operation == "discover" {
        return discovery::run(local, out).await;
    }
    if operation == "partials" {
        for resume::Checkpoint {
            id,
            bytes: size,
            revision,
        } in resume::pending(Path::new(directory))?
        {
            out.line(
                json!({"event":"partial","id":id,"bytes":size,"revision":revision}),
                format_args!("PARTIAL {id} {size}"),
            );
        }
        return Ok(());
    }
    if operation == "discard" {
        resume::discard_if_current(
            Path::new(directory),
            &rest[0],
            rest.get(1).map(String::as_str),
        )?;
        return Ok(());
    }
    if operation == "id" {
        return Ok(());
    }
    if operation == "peers" {
        for peer in local.trusted_peers()? {
            out.line(
                json!({"event":"peer", "fingerprint":peer}),
                format_args!("PEER {peer}"),
            );
        }
        return Ok(());
    }
    if operation == "forget" {
        local.pairing_machine().forget_peer(&rest[0])?;
        return Ok(());
    }
    let address = rest[0].parse::<SocketAddr>()?;
    let listening = matches!(
        operation.as_str(),
        "listen"
            | "pair-listen"
            | "receive"
            | "serve"
            | "control-listen"
            | "clipboard-listen"
            | "clipboard-sync-listen"
    );
    let clipboard = operation.starts_with("clipboard-");
    if operation.starts_with("control") || operation == "send" || clipboard {
        cd_proto::decode_fingerprint(&rest[1])?;
        if !local.is_peer_trusted(&rest[1]) {
            return Err("pair this peer first".into());
        }
    }
    let inbox = input_options
        .inbox
        .or_else(|| matches!(operation.as_str(), "receive" | "serve").then(|| Path::new(&rest[1])));
    if let Some(inbox) = inbox {
        std::fs::create_dir_all(inbox)?;
        let profile = Path::new(directory).canonicalize()?;
        let inbox = inbox.canonicalize()?;
        if inbox == profile
            || inbox.starts_with(profile.join("resume-v1"))
            || inbox.starts_with(profile.join("receipts-v1"))
        {
            return Err("choose an inbox separate from the identity directory".into());
        }
    }
    if matches!(operation.as_str(), "send" | "receive" | "serve") {
        resume::pending(Path::new(directory))?;
    }
    let bind = if listening {
        address
    } else {
        SocketAddr::new(
            if address.is_ipv4() {
                IpAddr::V4(Ipv4Addr::UNSPECIFIED)
            } else {
                IpAddr::V6(Ipv6Addr::UNSPECIFIED)
            },
            0,
        )
    };
    // A single attachment must not fill the shared connection with megabytes
    // ahead of input and heartbeats in debug builds. Only the attachment listener opts
    // into this smaller *per-stream receive* credit. Standalone sends retain
    // their normal bandwidth-delay budget.
    let node = std::sync::Arc::new(if input_options.inbox.is_some() {
        local.bind_for_control(bind)?
    } else {
        local.bind(bind)?
    });
    if listening {
        let address = node.local_addr()?;
        out.line(
            json!({"event":"listening", "address":address}),
            format_args!("LISTENING {address}"),
        );
        io::stdout().flush()?;
    }
    let mut commands = None;
    let (answer, closed) = if out.events
        && !clipboard
        && !input_options.native
        && std::env::var("CROSSDEVICE_WORKSPACE_STDIN").as_deref() == Ok("1")
    {
        if operation.starts_with("control") {
            let (rx, closed) = input::workspace_commands();
            commands = Some(rx);
            (None, Some(closed))
        } else {
            let (answer, closed) = workspace_pipe(operation.starts_with("pair"));
            (Some(answer), Some(closed))
        }
    } else {
        (None, None)
    };
    let in_session = std::cell::Cell::new(false);
    let mut stored_count = 0u64;
    let operation = async {
        match operation.as_str() {
            "pair-listen" | "pair" => {
                let confirm = |prompt| approve(prompt, out, answer);
                let result = if listening {
                    node.accept_pair(confirm).await?
                } else {
                    node.pair(address, confirm).await?
                };
                let fp = result.peer_cert_fp;
                out.line(
                    json!({"event":"paired", "fingerprint":fp}),
                    format_args!("PAIRED {fp}"),
                );
            }
            "listen" | "connect" => {
                let session = if listening {
                    node.accept_trusted().await?
                } else {
                    node.connect_trusted(address, &rest[1]).await?
                };
                tokio::time::timeout(
                    Duration::from_secs(10),
                    check_stream(session, !listening, out),
                )
                .await??;
            }
            "send" => {
                let path = Path::new(&rest[2]);
                let name = rest
                    .get(4)
                    .map(String::as_str)
                    .or_else(|| path.file_name()?.to_str())
                    .ok_or("expected a UTF-8 file name")?;
                let watch = output::SendWatch::default();
                let transfer = async {
                    watch.preparing(out, "scanning", 0, 0);
                    let source = resume::Source::prepare_with_progress(
                        Path::new(directory),
                        &rest[1],
                        path,
                        name,
                        |n, total| watch.preparing(out, "hashing", n, total),
                    )
                    .await?;
                    let task = source.as_ref().map(|s| s.id().to_owned());
                    watch.preparing(out, "connecting", 0, 0);
                    let session = node.connect_trusted(address, &rest[1]).await?;
                    watch.preparing(out, "negotiating", 0, 0);
                    let mut meter = output::Meter::default();
                    let result = send_with_status(
                        &session, path, name, source,
                        || node.is_peer_trusted(&rest[1]),
                        |n, total| watch.preparing(out, "verifying", n, total),
                        |bytes, total| {
                            if out.events {
                                watch.arm(json!({"event":"waiting","bytes":bytes,"total":total,"task":task}));
                                let (rate, eta) = meter.sample(bytes, total);
                                out.event(json!({"event":"progress","bytes":bytes,"total":total,"task":task,"rate":rate,"eta":eta}));
                            }
                        },
                    ).await;
                    session
                        .connection
                        .close(0u32.into(), b"file transfer finished");
                    let status = result?;
                    if status.reconfirmed && out.events {
                        out.event(json!({"event":"sent","bytes":status.bytes,"path":path,
                            "fingerprint":session.peer_fingerprint,"reconfirmed":true}));
                    } else {
                        out.file(true, status.bytes, path, &session.peer_fingerprint, false);
                    }
                    Ok::<_, Box<dyn Error>>(())
                };
                tokio::select! {
                    result = transfer => result?,
                    never = watch.watch(out), if out.events => match never {},
                }
            }
            "receive" | "serve" => loop {
                let received: Result<(), Box<dyn Error>> = async {
                    let session = node.accept_trusted().await?;
                    let mut meter=output::Meter::default();
                    if stored_count.is_multiple_of(256) {
                        cd_sync::transfer::prune_receipts(Path::new(directory));
                    }
                    stored_count+=1;
                    let stored = receive_with_status(
                        &node,
                        &session,
                        Path::new(&rest[1]),
                        |path, bytes, total| {
                            let (rate,eta)=meter.sample(bytes,total);
                            out.event(json!({"event":"receiving","rate":rate,"eta":eta, "bytes":bytes, "total":total,
                            "path":path, "fingerprint":session.peer_fingerprint}));
                        },
                    )
                    .await?;
                    if stored.reconfirmed {
                        out.line(json!({"event":"reconfirmed","bytes":stored.bytes,"fingerprint":session.peer_fingerprint}),
                            format_args!("RECONFIRMED {} {}",stored.bytes,session.peer_fingerprint));
                    } else {
                        out.file(false, stored.bytes, &stored.path, &session.peer_fingerprint, false);
                    }
                    Ok(())
                }
                .await;
                if operation == "receive" {
                    received?;
                    break;
                }
                if let Err(error) = received {
                    out.error(&error);
                }
            },
            "clipboard-sync" | "clipboard-sync-listen" => {
                tokio::time::timeout(
                    clipboard::WINDOW,
                    clipboard::sync(out, &node, address, &rest[1], listening),
                )
                .await
                .map_err(|_| "clipboard authorization expired")??;
            }
            "clipboard-send" | "clipboard-listen" => {
                tokio::time::timeout(
                    clipboard::WINDOW,
                    clipboard::run(out, &node, address, &rest[1], listening),
                )
                .await
                .map_err(|_| "clipboard authorization expired")??;
            }
            "control" | "control-listen" => {
                let (session, role) = if listening {
                    let session = node.accept_trusted().await?;
                    if session.peer_fingerprint != rest[1] {
                        session
                            .connection
                            .close(1u32.into(), b"unexpected input peer");
                        return Err("unexpected input peer".into());
                    }
                    (session, Role::Receiver)
                } else {
                    (
                        node.connect_trusted(address, &rest[1]).await?,
                        Role::Controller,
                    )
                };
                in_session.set(true);
                input::run(&node, &session, role, &input_options, out, commands).await?;
            }
            _ => unreachable!(),
        }
        Ok(())
    };
    let result = tokio::select! {
        result = operation => result,
        end = async {
            if let Some(eof) = closed {
                if matches!(eof.await, Ok(PipeEnd::Quit)) {
                    if !in_session.get() {
                        return PipeEnd::Quit;
                    }
                    // The command is already queued. Let the session exchange
                    // End frames under its normal liveness deadline.
                    std::future::pending::<()>().await;
                }
            } else {
                workspace_closed(out).await;
            }
            PipeEnd::Closed
        } => match end {
            PipeEnd::Quit => Ok(()),
            PipeEnd::Closed => Err("workspace closed".into()),
        },
        signal = tokio::signal::ctrl_c() => {
            signal?;
            Err("interrupted".into())
        }
    };
    // Application receipts are already complete. Bound QUIC's final packet drain,
    // whose duration also reflects time spent opening a native window.
    let _ = tokio::time::timeout(Duration::from_secs(2), node.wait_idle()).await;
    result
}
