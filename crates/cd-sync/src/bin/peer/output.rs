use serde_json::{json, Value};
use std::fmt::Arguments;
use std::io::{self, Write};
use std::path::Path;

#[derive(Clone, Copy)]
pub(super) struct Output {
    pub events: bool,
}

type LastProgress = std::cell::Cell<Option<(tokio::time::Instant, u64, u64)>>;

impl Output {
    /// Emit a single advisory per stall, only after the first progress report.
    /// Local hashing and connection setup have no confirmed byte count yet.
    pub async fn watch_progress(
        self,
        last: &LastProgress,
        task: Option<&str>,
    ) -> std::convert::Infallible {
        use tokio::time::{sleep_until, Duration, Instant};
        const QUIET: Duration = Duration::from_secs(5);
        loop {
            let start = last.get().map_or_else(Instant::now, |(time, _, _)| time);
            sleep_until(start + QUIET).await;
            if let Some((time, bytes, total)) = last.get() {
                if time.elapsed() >= QUIET {
                    last.set(None);
                    self.event(
                        json!({"event":"waiting", "bytes":bytes, "total":total, "task":task}),
                    );
                }
            }
        }
    }

    pub fn screens(
        self,
        peer: &str,
        displays: Vec<cd_sync::input::preview::Display>,
        revision: String,
    ) {
        self.event(
            json!({"event":"screens","fingerprint":peer,"screens":displays,"revision":revision}),
        );
    }
    pub fn mapped(
        self,
        peer: &str,
        request: u64,
        side: Option<cd_geometry::Side>,
        preview: Option<cd_sync::input::preview::Preview>,
    ) {
        self.event(json!({"event":"mapped","request":request,"fingerprint":peer,"side":side,
            "entry":preview.as_ref().and_then(|p|p.entry),"estimated":preview.as_ref().is_some_and(|p|p.estimated),
            "usable":preview.as_ref().and_then(|p|p.usable),"valid":preview.is_some()}));
    }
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

/// Exclude already transferred bytes and the preflight scan from throughput.
#[derive(Default)]
pub struct Meter(Option<(std::time::Instant, u64)>);
impl Meter {
    pub fn sample(&mut self, bytes: u64, total: u64) -> (u64, Option<u64>) {
        let (start, offset) = self
            .0
            .get_or_insert_with(|| (std::time::Instant::now(), bytes));
        let elapsed = start.elapsed().as_secs_f64();
        let rate = if elapsed < 0.05 {
            0
        } else {
            (bytes.saturating_sub(*offset) as f64 / elapsed) as u64
        };
        (
            rate,
            (rate > 0).then(|| total.saturating_sub(bytes).div_ceil(rate)),
        )
    }
}
