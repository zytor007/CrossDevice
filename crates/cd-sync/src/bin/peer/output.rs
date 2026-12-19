use serde_json::{json, Value};
use std::fmt::Arguments;
use std::io::{self, Write};
use std::path::Path;

#[derive(Clone, Copy)]
pub(super) struct Output {
    pub events: bool,
}

/// One timer observes all stages without restarting the underlying I/O.
#[derive(Default)]
pub struct SendWatch(std::cell::RefCell<Option<(tokio::time::Instant, Value)>>);

impl SendWatch {
    pub fn preparing(&self, out: Output, phase: &str, bytes: u64, total: u64) {
        if out.events {
            let mut event = json!({"event":"preparing","phase":phase,"bytes":bytes,"total":total});
            out.event(event.clone());
            event["delayed"] = json!(true);
            self.arm(event);
        }
    }

    pub fn arm(&self, advisory: Value) {
        self.0
            .replace(Some((tokio::time::Instant::now(), advisory)));
    }

    pub async fn watch(&self, out: Output) -> std::convert::Infallible {
        use tokio::time::{sleep_until, Duration, Instant};
        const QUIET: Duration = Duration::from_secs(5);
        loop {
            let start = self
                .0
                .borrow()
                .as_ref()
                .map_or_else(Instant::now, |(time, _)| *time);
            sleep_until(start + QUIET).await;
            let mut last = self.0.borrow_mut();
            if last
                .as_ref()
                .is_some_and(|(time, _)| time.elapsed() >= QUIET)
            {
                if let Some((_, advisory)) = last.take() {
                    out.event(advisory);
                }
            }
        }
    }
}

impl Output {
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
            let detail = message.to_string();
            if detail == super::USAGE {
                eprintln!("{}\n{}", super::language::text("cli.usage"), super::USAGE);
            } else {
                eprintln!("{}", super::language::advice(&detail));
                eprintln!("{detail}");
            }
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
