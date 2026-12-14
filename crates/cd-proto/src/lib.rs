//! Protocol definitions for CrossDevice communication
//!
//! Defines all message types used in QUIC-based cross-device synchronization.

pub mod collaboration;
pub mod control;
pub mod identity;

pub use control::*;
pub use identity::*;
