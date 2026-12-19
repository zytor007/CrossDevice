use super::Output;
use super::{
    input, parse, phase_name, terminal_commands, Command, EditKey, InputEvent, Notice, Options,
    Role,
};
use cd_sync::{NetworkNode, TrustedConnection};
use serde_json::json;
use std::error::Error;
use std::ffi::{c_char, CStr, CString};
use std::fs::{File, OpenOptions};
use std::io::{self, Write};
use std::os::unix::fs::OpenOptionsExt;
use std::path::Path;
use std::time::Duration;
use tokio::sync::mpsc;

extern "C" {
    fn cd_ui_localize(json: *const c_char);
    fn cd_ui_open(controller: i32, path: *const c_char) -> i32;
    fn cd_ui_command() -> *const c_char;
    fn cd_ui_error() -> *const c_char;
    fn cd_ui_pump();
    fn cd_ui_edge(edge: *const c_char);
    fn cd_ui_state(state: *const c_char, serial: u64);
    fn cd_ui_text(text: *const c_char);
    fn cd_ui_move(x: u16, y: u16);
    fn cd_ui_click(right: i32);
    fn cd_ui_scroll(lines: i16);
    fn cd_ui_key(key: i32);
    fn cd_ui_inbox(enabled: i32);
    fn cd_ui_message(text: *const c_char);
    fn cd_ui_close();
}

/// Only the CLI main thread pumps AppKit or accesses its views.
struct Window {
    _note_lock: Option<File>,
}

fn ignored_message(reason: &str) -> CString {
    let key = match reason {
        "another file is being sent" => "pad.busy",
        "the peer has no file inbox" => "pad.no_inbox",
        "invalid input" => "pad.invalid",
        "edge crossing blocked" => "pad.blocked",
        _ => "pad.unavailable",
    };
    CString::new(crate::language::text(key)).unwrap()
}

fn open_note(path: &str) -> io::Result<File> {
    let path = Path::new(path);
    let name = path
        .file_name()
        .and_then(|n| n.to_str())
        .ok_or_else(|| io::Error::other("expected a note file name"))?;
    let mut options = OpenOptions::new();
    options
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .mode(0o600);
    // The editor atomically replaces the note on save. Keep its lock on a stable sibling.
    let lock = options.open(path.with_file_name(format!(".{name}.crossdevice.lock")))?;
    lock.try_lock()
        .map_err(|e| io::Error::other(format!("could not lock note {name:?}: {e}")))?;
    match path.symlink_metadata() {
        Ok(meta) if !meta.is_file() => {
            return Err(io::Error::other("choose a regular UTF-8 note file"))
        }
        Ok(_) => {}
        Err(error) if error.kind() == io::ErrorKind::NotFound => {
            options.create_new(true).open(path)?;
        }
        Err(error) => return Err(error),
    }
    Ok(lock)
}

impl Drop for Window {
    fn drop(&mut self) {
        unsafe { cd_ui_close() }
    }
}

impl Window {
    fn open(role: Role, path: Option<&str>) -> Result<Self, Box<dyn Error>> {
        let name = path.map(|p| CString::new(p.as_bytes())).transpose()?;
        let window = Self {
            _note_lock: path.map(open_note).transpose()?,
        };
        if unsafe {
            cd_ui_localize(crate::language::panel().as_ptr());
            cd_ui_open(
                i32::from(role == Role::Controller),
                name.as_ref().map_or(std::ptr::null(), |n| n.as_ptr()),
            )
        } == 0
        {
            window.check_save()?;
            return Err("open the panel from a logged-in macOS desktop session".into());
        }
        Ok(window)
    }

    fn update(&self, notice: Notice, out: Output, peer: &str) -> io::Result<()> {
        match notice {
            Notice::Screens(displays, revision) => out.screens(peer, displays, revision),
            Notice::Mapped(request, side, preview) => {
                let edge =
                    CString::new(side.map(|s| s.to_string()).unwrap_or_default()).expect("side");
                unsafe { cd_ui_edge(edge.as_ptr()) };
                out.mapped(peer, request, side, preview);
            }
            Notice::State(phase, serial) => {
                let name = CString::new(phase_name(phase)).expect("static phase name");
                unsafe { cd_ui_state(name.as_ptr(), serial) };
                out.line(
                    json!({"event":"state", "phase":phase_name(phase), "serial":serial}),
                    format_args!("STATE {} {serial}", phase_name(phase)),
                );
                io::stdout().flush()?;
            }
            Notice::Ignored(reason) => {
                eprintln!("{reason}");
                unsafe { cd_ui_message(ignored_message(reason).as_ptr()) };
            }
            Notice::FileSupport(enabled) => unsafe { cd_ui_inbox(i32::from(enabled)) },
            Notice::DropTargetReady => unsafe {
                cd_ui_message(
                    CString::new(crate::language::text("pad.release"))
                        .unwrap()
                        .as_ptr(),
                )
            },
            Notice::File { sent, path, bytes } => {
                let verb = crate::language::text(if sent { "pad.sent" } else { "pad.saved" });
                let name = path.file_name().unwrap_or_default();
                out.file(sent, bytes, &path, peer, true);
                let message = CString::new(format!("{verb} · {}", name.to_string_lossy()))
                    .map_err(io::Error::other)?;
                unsafe { cd_ui_message(message.as_ptr()) };
            }
            Notice::FileError(error) => {
                out.event(json!({"event":"file_error","message":error}));
                eprintln!("file transfer: {error}");
                let message = CString::new(crate::language::advice(&error.to_string()))
                    .map_err(io::Error::other)?;
                unsafe { cd_ui_message(message.as_ptr()) };
            }
            Notice::Input(event) => match event {
                InputEvent::Text(text) => {
                    let text = CString::new(text).map_err(io::Error::other)?;
                    unsafe { cd_ui_text(text.as_ptr()) };
                }
                InputEvent::Move { x, y } => unsafe { cd_ui_move(x, y) },
                InputEvent::Click(button) => unsafe {
                    cd_ui_click(i32::from(button == input::Button::Right))
                },
                InputEvent::Scroll(lines) => unsafe { cd_ui_scroll(lines) },
                InputEvent::Key(key) => unsafe {
                    cd_ui_key(match key {
                        EditKey::Enter => 0,
                        EditKey::Tab => 1,
                        EditKey::Backspace => 2,
                        EditKey::Left => 3,
                        EditKey::Right => 4,
                        EditKey::Up => 5,
                        EditKey::Down => 6,
                    })
                },
            },
        }
        self.check_save()
    }

    fn check_save(&self) -> io::Result<()> {
        let error = unsafe { cd_ui_error() };
        if !error.is_null() {
            return Err(io::Error::other(
                unsafe { CStr::from_ptr(error) }
                    .to_string_lossy()
                    .into_owned(),
            ));
        }
        Ok(())
    }
}

pub(super) async fn run(
    node: &std::sync::Arc<NetworkNode>,
    session: &TrustedConnection,
    role: Role,
    options: &Options<'_>,
    tx: mpsc::Sender<Command>,
    rx: mpsc::Receiver<Command>,
    out: Output,
) -> Result<(), Box<dyn Error>> {
    let window = Window::open(role, options.note)?;
    terminal_commands(tx.clone());
    let (updates, mut pending) = mpsc::channel(256);
    let (node, peer, inbox) = (
        node.clone(),
        session.clone(),
        options.inbox.map(Path::to_owned),
    );
    // AppKit can enter a nested tracking loop while a button is held or a window is
    // being resized. Keep QUIC and the peer heartbeat independent of those events.
    let mut network = tokio::task::JoinSet::new();
    let screens = options.screens.clone();
    network.spawn(async move {
        input::run_session(
            &node,
            &peer,
            role,
            inbox.as_deref(),
            screens,
            rx,
            |notice| {
                updates
                    .try_send(notice)
                    .map_err(|_| io::Error::other("the input panel cannot keep up"))
            },
        )
        .await
    });
    let mut ui = tokio::time::interval(Duration::from_millis(12));
    ui.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
    loop {
        tokio::select! {
            notice = pending.recv() => match notice {
                Some(notice) => window.update(notice, out, &session.peer_fingerprint)?,
                None => return Ok(network.join_next().await.expect("one input session")??),
            },
            _ = ui.tick() => {
                unsafe { cd_ui_pump() };
                window.check_save()?;
                while !tx.is_closed() && tx.capacity() > 0 {
                    let command = unsafe { cd_ui_command() };
                    if command.is_null() { break; }
                    let line = unsafe { CStr::from_ptr(command) }.to_str()?;
                    if let Some(cmd) = parse(line) {
                        tx.try_send(cmd)?;
                    }
                }
            }
        }
    }
}
