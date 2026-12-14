//! CrossDevice Core Library
//!
//! Provides fundamental functionality for cross-device input ownership management.

pub mod ownership;

pub use ownership::{
    OwnershipAction, OwnershipEvent, OwnershipMachine, OwnershipState, SuspendReason,
};

// Re-export key types for easier access
pub use instant::Instant;
pub use ownership::DeviceId;
