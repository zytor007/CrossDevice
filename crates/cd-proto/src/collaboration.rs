//! Application messages exchanged after mutual authorization.

use serde::{Deserialize, Serialize};

pub const COLLAB_VERSION: u16 = 1;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ResumeOffer {
    pub task: [u8; 16],
    pub digest: [u8; 32],
}

#[derive(Debug, Serialize, Deserialize)]
pub enum FileRequest {
    Offer {
        version: u16,
        name: String,
        bytes: u64,
        // Version 1 readers ignore this optional extension and answer Ready.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        resume_v1: Option<ResumeOffer>,
        // Independent of block resume so small and empty files work with
        // older readers (which simply ignore this extension).
        #[serde(default, skip_serializing_if = "Option::is_none")]
        receipt_v1: Option<ResumeOffer>,
    },
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub enum FileReply {
    Ready,
    ResumeV1 { offset: u64, prefix: [u8; 32] },
    FirstBlockStored,
    ReconfirmedV1(ResumeOffer),
    Saved,
    Rejected(String),
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub enum InputEvent {
    Text(String),
    Move { x: u16, y: u16 },
    Click(Button),
    Scroll(i16),
    Key(EditKey),
}

impl InputEvent {
    pub fn is_valid(&self) -> bool {
        match self {
            Self::Text(text) => {
                !text.is_empty() && text.len() <= 4096 && !text.chars().any(char::is_control)
            }
            Self::Scroll(lines) => (-120..=120).contains(lines),
            _ => true,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
pub enum Button {
    Left,
    Right,
}

#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
pub enum EditKey {
    Enter,
    Tab,
    Backspace,
    Left,
    Right,
    Up,
    Down,
}

/// Oriented desktop coordinates, relative to the primary display. Only
/// geometry crosses the link, never display names, serials or OS handles.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Display {
    #[serde(default)]
    pub x: i32,
    #[serde(default)]
    pub y: i32,
    pub width: u32,
    pub height: u32,
    pub pixels_w: Option<u32>,
    pub pixels_h: Option<u32>,
    pub scale: f64,
    pub mm_w: Option<f64>,
    pub mm_h: Option<f64>,
    pub rotation: Option<u16>,
}

/// The controller allocates a new serial number for each handoff on this stream.
#[derive(Debug, PartialEq, Serialize, Deserialize)]
pub enum InputFrame {
    Hello {
        version: u16,
        #[serde(default)]
        screens_v1: bool,
    },
    Ready {
        inbox: bool,
        #[serde(default)]
        screens_v1: bool,
    },
    ScreensV1(Vec<Display>),
    Offer(u64),
    Granted(u64),
    Rejected(u64),
    Release(u64),
    Released(u64),
    Input {
        serial: u64,
        event: InputEvent,
    },
    Heartbeat,
    End,
}

/// One text-only exchange per authorized connection. Never log the payload.
#[derive(Serialize, Deserialize)]
pub enum ClipboardFrame {
    TextOffer { version: u16, bytes: u32 },
    TextReady { version: u16, max_bytes: u32 },
    Text(String),
    Applied,
    Declined,
}

/// Separate from one-shot offers. Never derive Debug for payloads.
#[derive(Serialize, Deserialize)]
pub enum TextSyncFrame {
    Hello { version: u16, both: bool },
    Change { serial: u64, text: String },
    Receipt { serial: u64, applied: bool },
    Ping,
}
