use serde_json::{json, Value};
use std::fmt::Arguments;
use std::io::{self, Write};
use std::path::Path;

#[derive(Clone, Copy)]
pub(super) struct Output {
    pub events: bool,
}

impl Output {
    pub fn line(self, event: Value, terminal: Arguments<'_>) {
        if self.events {
            self.event(event);
        } else {
            println!("{terminal}");
        }
    }

    pub fn event(self, event: Value) {
        if self.events {
            // A closed workspace has no reader for a helper's final event.
            let _ = writeln!(io::stdout().lock(), "{event}");
        }
    }

    pub fn error(self, message: &dyn std::fmt::Display) {
        if self.events {
            self.event(json!({"event":"error", "message":message.to_string()}));
        } else {
            eprintln!("{message}");
        }
    }

    pub fn file(self, sent: bool, bytes: u64, path: &Path, peer: &str, session: bool) {
        let event = json!({
            "event": if sent { "sent" } else { "received" },
            "bytes": bytes, "fingerprint": peer, "path": path
        });
        let verb = if sent { "SENT" } else { "RECEIVED" };
        let name = path.file_name().unwrap_or_default();
        if session {
            self.line(event, format_args!("{verb} {bytes} {name:?}"));
        } else if sent {
            self.line(event, format_args!("{verb} {bytes} {peer}"));
        } else {
            self.line(event, format_args!("{verb} {bytes} {peer} {name:?}"));
        }
    }
}
