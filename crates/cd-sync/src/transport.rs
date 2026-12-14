//! Transport layer wrapper for QUIC communication
//!
//! Provides high-level transport primitives over QUIC.

use crate::pairing::{PairingMachine, PairingSessions};
use cd_transport::identity::Identity;
use std::sync::Arc;

/// High-level transport abstraction
#[derive(Debug)]
pub struct TransportLayer {
    /// Device identity
    pub identity: Identity,
    pub(crate) profile: Option<std::path::PathBuf>,
    /// Trust decisions are shared by every pairing machine on this transport.
    store: cd_store::Store,
    sessions: Arc<PairingSessions>,
}

impl TransportLayer {
    /// Create new transport layer with identity
    pub fn new(identity: Identity) -> Self {
        Self {
            identity,
            profile: None,
            store: cd_store::Store::new(),
            sessions: Default::default(),
        }
    }

    /// Add persistent store backend
    pub fn with_store(mut self, store: cd_store::Store) -> Self {
        self.store = store;
        self
    }

    pub fn pairing_machine(&self) -> PairingMachine {
        PairingMachine::from_transport(
            self.identity.clone(),
            self.store.clone(),
            self.sessions.clone(),
        )
    }

    /// Get device ID
    pub fn device_id(&self) -> String {
        self.identity.device_id.clone()
    }

    /// Get certificate fingerprint
    pub fn cert_fp(&self) -> String {
        self.identity.fingerprint()
    }

    /// Check if peer is whitelisted
    pub fn is_peer_trusted(&self, peer_cert_fp: &str) -> bool {
        self.store.is_whitelisted(peer_cert_fp)
    }

    pub fn trusted_peers(&self) -> Result<Vec<String>, cd_store::store::StoreError> {
        let mut peers = self.store.load_whitelisted_peers()?;
        peers.sort_unstable();
        Ok(peers)
    }
}
