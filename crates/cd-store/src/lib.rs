//! Persistent Storage Backend for CrossDevice
//!
//! Provides disk-based persistence for device whitelists and configuration.

pub mod store;

pub use store::{Store, StoreConfig};

use parking_lot::RwLock;
use serde::{Deserialize, Serialize};
use std::sync::Arc;

/// Device whitelist entry
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct WhitelistEntry {
    /// Peer certificate fingerprint
    pub peer_fingerprint: String,
    /// When pairing was completed
    pub paired_at: u64,
    /// Session key identifier (optional)
    pub session_key_id: Option<String>,
}

/// Thread-safe in-memory storage with optional file persistence
pub type InMemoryStore = Arc<RwLock<Store>>;

impl From<&WhitelistEntry> for String {
    fn from(entry: &WhitelistEntry) -> Self {
        entry.peer_fingerprint.clone()
    }
}
