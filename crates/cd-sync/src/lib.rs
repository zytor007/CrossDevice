//! CrossDevice QUIC Synchronization Library
//!
//! Implements secure cross-device synchronization using QUIC transport
//! with SAS-based pairing verification and persistent device whitelisting.

pub mod clipboard;
pub mod input;
pub mod network;
pub mod pairing;
pub mod store;
pub mod transfer;
pub mod transport;

// Re-export key types
pub use pairing::{
    PairBegin, PairConfirm, PairOutcome, PairPreview, PairingError, PairingMachine, Result,
};

pub use cd_transport::identity::Identity;
pub use network::{NetworkError, NetworkNode, PairingPrompt, TrustedConnection};
pub use store::{InMemoryStore, Store, StoreConfig};
pub use transport::TransportLayer;

/// Version information
pub const VERSION: &str = env!("CARGO_PKG_VERSION");

/// Default pairing timeout in seconds
pub const DEFAULT_PAIRING_TIMEOUT_SECS: u64 = 60;
