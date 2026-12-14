//! QUIC Transport Layer for CrossDevice
//!
//! Provides low-level transport primitives for cross-device communication
//! using QUIC protocol with built-in identity management.

pub mod identity;
pub mod quic;
mod tls;

pub use identity::Identity;

/// QUIC connection result type
pub type ConnectionResult<T> = std::result::Result<T, Box<dyn std::error::Error>>;

/// Identity associated with a transport endpoint.
#[derive(Debug)]
pub struct Endpoint {
    /// Our identity
    pub identity: Identity,
}

impl Endpoint {
    pub fn new(identity: Identity) -> Self {
        Self { identity }
    }

    /// Get our device ID
    pub fn device_id(&self) -> String {
        self.identity.device_id.clone()
    }

    /// Get our certificate fingerprint
    pub fn cert_fp(&self) -> String {
        self.identity.fingerprint()
    }
}
