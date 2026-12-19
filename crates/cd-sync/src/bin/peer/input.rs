use super::Output;
use cd_sync::input::{self, Button, Command, EditKey, InputEvent, Notice, Phase, Role};
use cd_sync::{NetworkNode, TrustedConnection};
use serde_json::json;
use std::error::Error;
use std::io::{self, BufRead, Write};
use std::path::Path;
use tokio::sync::mpsc;

#[cfg(target_os = "macos")]
#[path = "macos.rs"]
mod macos;

const COMMANDS: &str = "handoff | edge | accept N | reject N | return | take | suspend | resume | lock | unlock | permission on/off | text TEXT | move X Y | preview SERIAL X Y | click left/right | scroll N | key enter/tab/backspace/left/right/up/down | file PATH | quit";

#[derive(Default)]
pub(super) struct Options<'a> {
    pub(super) native: bool,
    screens: Option<Vec<input::preview::Display>>,
    note: Option<&'a str>,
    pub(super) inbox: Option<&'a Path>,
}

impl<'a> Options<'a> {
    pub(super) fn from_args(operation: &str, args: &'a [String]) -> Option<Self> {
        let mut options = Self::default();
        let mut args = args.iter().map(String::as_str);
        while let Some(flag) = args.next() {
            match (operation, flag) {
                (_, "--screens") if options.screens.is_none() => {
                    let screens: Vec<_> = serde_json::from_str(args.next()?).ok()?;
                    if !input::preview::valid_snapshot(&screens) {
                        return None;
                    }
                    options.screens = Some(screens);
                }
                ("control", "--pad") if !options.native => options.native = true,
                ("control-listen", "--editor") if !options.native => {
                    options.native = true;
                    options.note = Some(args.next()?);
                }
                ("control-listen", "--inbox") if options.inbox.is_none() => {
                    options.inbox = Some(Path::new(args.next()?));
                }
                _ => return None,
            }
        }
        Some(options)
    }

    pub(super) fn check_platform(&self) -> Result<(), Box<dyn Error>> {
        if self.native && !cfg!(target_os = "macos") {
            return Err("the input pad and note window require macOS".into());
        }
        Ok(())
    }
}

fn parse(line: &str) -> Option<Command> {
    if let Some(json) = line.strip_prefix("map ") {
        return Some(Command::Map(serde_json::from_str(json).ok()?));
    }
    if let Some(path) = line.strip_prefix("file ").filter(|p| !p.is_empty()) {
        return Some(Command::File(path.into()));
    }
    if let Some(text) = line.strip_prefix("text ") {
        let event = InputEvent::Text(text.to_owned());
        return event.is_valid().then_some(Command::Input(event));
    }
    let words: Vec<_> = line.split_whitespace().collect();
    Some(match words.as_slice() {
        ["handoff"] => Command::Handoff,
        ["edge"] => Command::Edge,
        ["unmap"] => Command::Unmap(0),
        ["unmap", request] => Command::Unmap(request.parse().ok()?),
        ["border", side, pos] => {
            use cd_geometry::Side;
            let side = serde_json::from_value(json!(side)).ok()?;
            let percent: u8 = pos.parse().ok()?;
            if percent > 100 {
                return None;
            }
            let along = (f64::from(percent) * 65535. / 100.).round() as u16;
            let start = match side {
                Side::Left => [0, along],
                Side::Right => [65535, along],
                Side::Top => [along, 0],
                Side::Bottom => [along, 65535],
            };
            Command::Border(side, start)
        }
        ["border", side, x, y] => Command::Border(
            serde_json::from_value(json!(side)).ok()?,
            [x.parse().ok()?, y.parse().ok()?],
        ),
        ["preview", serial, x, y] => {
            Command::PreviewPosition(serial.parse().ok()?, [x.parse().ok()?, y.parse().ok()?])
        }
        ["accept", id] => Command::Accept(id.parse().ok()?),
        ["reject", id] => Command::Reject(id.parse().ok()?),
        ["return"] => Command::Return,
        ["take"] => Command::Take,
        ["suspend"] => Command::Suspend,
        ["resume"] => Command::Resume,
        ["lock"] => Command::Locked(true),
        ["unlock"] => Command::Locked(false),
        ["permission", "on"] => Command::Permission(true),
        ["permission", "off"] => Command::Permission(false),
        ["fullscreen", "on"] => Command::Fullscreen(true),
        ["fullscreen", "off"] => Command::Fullscreen(false),
        ["drag", "on"] => Command::Drag(true),
        ["drag", "off"] => Command::Drag(false),
        ["quit"] => Command::Quit,
        ["move", x, y] => Command::Input(InputEvent::Move {
            x: x.parse().ok()?,
            y: y.parse().ok()?,
        }),
        ["click", "left"] => Command::Input(InputEvent::Click(Button::Left)),
        ["click", "right"] => Command::Input(InputEvent::Click(Button::Right)),
        ["scroll", lines] => Command::Input(InputEvent::Scroll(lines.parse().ok()?)),
        ["key", key] => Command::Input(InputEvent::Key(match *key {
            "enter" => EditKey::Enter,
            "tab" => EditKey::Tab,
            "backspace" => EditKey::Backspace,
            "left" => EditKey::Left,
            "right" => EditKey::Right,
            "up" => EditKey::Up,
            "down" => EditKey::Down,
            _ => return None,
        })),
        _ => return None,
    })
}

fn terminal_commands(tx: mpsc::Sender<Command>) -> tokio::sync::oneshot::Receiver<super::PipeEnd> {
    let (closed, eof) = tokio::sync::oneshot::channel();
    // A terminal read must not block process shutdown when the other device quits.
    std::thread::spawn(move || {
        for line in io::stdin().lock().lines() {
            let Ok(line) = line else { break };
            if let Some(cmd) = parse(&line) {
                let quit = matches!(cmd, Command::Quit);
                if matches!(cmd, Command::Input(InputEvent::Move { .. })) {
                    input::trace_move("stdin");
                }
                if tx.blocking_send(cmd).is_err() {
                    break;
                }
                if quit {
                    let _ = closed.send(super::PipeEnd::Quit);
                    return;
                }
            } else {
                eprintln!("{}\n{COMMANDS}", super::language::text("cli.commands"));
            }
        }
        let _ = closed.send(super::PipeEnd::Closed);
    });
    eof
}

pub(super) fn workspace_commands() -> (
    mpsc::Receiver<Command>,
    tokio::sync::oneshot::Receiver<super::PipeEnd>,
) {
    let (tx, rx) = mpsc::channel(32);
    (rx, terminal_commands(tx))
}

fn phase_name(phase: Phase) -> &'static str {
    match phase {
        Phase::Local => "local",
        Phase::Pending => "pending",
        Phase::Remote => "remote",
        Phase::Returning => "returning",
        Phase::Suspended => "suspended",
    }
}

pub(super) async fn run(
    node: &std::sync::Arc<NetworkNode>,
    session: &TrustedConnection,
    role: Role,
    options: &Options<'_>,
    out: Output,
    commands: Option<mpsc::Receiver<Command>>,
) -> Result<(), Box<dyn Error>> {
    #[cfg(target_os = "macos")]
    if options.native {
        let (tx, rx) = mpsc::channel(32);
        return macos::run(node, session, role, options, tx, rx, out).await;
    }
    let rx = commands.unwrap_or_else(|| {
        if !out.events {
            eprintln!("{}\n{COMMANDS}", super::language::text("cli.commands"));
        }
        workspace_commands().0
    });
    let mut serial = 0;
    input::run_session(
        node,
        session,
        role,
        options.inbox,
        options.screens.clone(),
        rx,
        |notice| {
            match notice {
                Notice::Screens(displays, revision) => {
                    out.screens(&session.peer_fingerprint, displays, revision)
                }
                Notice::Mapped(request, side, preview) => {
                    out.mapped(&session.peer_fingerprint, request, side, preview)
                }
                Notice::State(phase, id) => {
                    serial = id;
                    out.line(
                        json!({"event":"state","phase":phase_name(phase),"serial":id}),
                        format_args!("STATE {} {id}", phase_name(phase)),
                    )
                }
                Notice::Input(event) => out.line(
                    json!({"event":"input", "input":event,"serial":serial}),
                    format_args!("INPUT {event:?}"),
                ),
                Notice::Ignored(reason) => out.line(
                    json!({"event":"ignored", "message":reason}),
                    format_args!("IGNORED {reason}"),
                ),
                Notice::FileSupport(true) => eprintln!("{}", super::language::text("cli.inbox")),
                Notice::FileSupport(false) => {}
                Notice::DropTargetReady => eprintln!("{}", super::language::text("cli.drop")),
                Notice::File { sent, path, bytes } => {
                    out.file(sent, bytes, &path, &session.peer_fingerprint, true);
                }
                Notice::FileError(error) => out.line(
                    json!({"event":"file_error","message":error}),
                    format_args!("FILE_ERROR {error}"),
                ),
            }
            io::stdout().flush()
        },
    )
    .await?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::{parse, Command};

    #[test]
    fn pending_pointer_preview_requires_bounded_coordinates() {
        assert!(matches!(
            parse("preview 7 0 65535"),
            Some(Command::PreviewPosition(7, [0, 65535]))
        ));
        assert!(parse("preview 7 0 65536").is_none());
        assert!(parse("preview 7 -1 20").is_none());
    }
}
