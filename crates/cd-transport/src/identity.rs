//! Identity management for QUIC transport layer
//!
//! Provides cryptographic identity structure including certificates
//! and private key management.

use ring::signature::{self, Ed25519KeyPair, KeyPair};
use serde::{Deserialize, Serialize};
use std::fmt;

mod file;
pub use file::IdentityFileError;

/// Device identifier (base58 encoded BLAKE3 hash)
pub type DeviceId = String;

/// Certificate fingerprint type alias
pub type CertFingerprint = String;

/// 32-byte public key for X25519 key exchange
pub type PublicKey = [u8; 32];

#[derive(Debug, thiserror::Error)]
#[error("peer public key does not contribute to X25519 key agreement")]
pub struct InvalidPeerKey;

/// 32-byte secret key for signing
#[derive(Clone)]
pub struct SecretKey(x25519_dalek::StaticSecret);

impl SecretKey {
    pub fn random() -> Self {
        Self(x25519_dalek::StaticSecret::random_from_rng(
            rand::rngs::OsRng,
        ))
    }

    pub fn public_key(&self) -> PublicKey {
        x25519_dalek::PublicKey::from(&self.0).to_bytes()
    }

    fn signing_key(&self) -> Ed25519KeyPair {
        let seed = blake3::derive_key(
            "CrossDevice transport Ed25519 signing seed v1",
            self.0.as_bytes(),
        );
        Ed25519KeyPair::from_seed_unchecked(&seed).expect("32-byte Ed25519 seed")
    }
}

/// Certificate containing public identity information
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Certificate {
    /// Public key for encryption/verification
    pub public_key: PublicKey,
    /// Human-readable device name
    pub device_name: String,
    /// Certificate issuance timestamp (Unix seconds)
    pub issued_at: u64,
    /// Certificate expiry timestamp (Unix seconds)
    pub expires_at: u64,
    /// Version of certificate format
    pub version: u32,
    /// Ed25519 verification key, present on version 2 certificates.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub signing_public_key: Option<PublicKey>,
}

impl Certificate {
    pub fn new(public_key: PublicKey, device_name: String) -> Self {
        use std::time::{SystemTime, UNIX_EPOCH};

        let now = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .expect("Time went backwards")
            .as_secs();

        // Validity period: 1 year
        let validity_period = 31536000;

        Self {
            public_key,
            device_name,
            issued_at: now,
            expires_at: now + validity_period,
            version: 1,
            signing_public_key: None,
        }
    }

    /// Compute fingerprint using BLAKE3 hash
    pub fn fingerprint(&self) -> [u8; 32] {
        let data = self.serialize_for_hash();
        blake3::hash(&data).into()
    }

    /// Get base58-encoded fingerprint
    pub fn fingerprint_b58(&self) -> String {
        bs58::encode(self.fingerprint()).into_string()
    }

    /// Serialize certificate for hashing/signing
    pub fn serialize_for_hash(&self) -> Vec<u8> {
        let mut result = Vec::new();
        result.extend_from_slice(&self.version.to_le_bytes());
        result.extend_from_slice(&self.public_key);
        result.extend_from_slice(self.device_name.as_bytes());
        result.extend_from_slice(&self.issued_at.to_le_bytes());
        result.extend_from_slice(&self.expires_at.to_le_bytes());
        if let Some(key) = self.signing_public_key {
            result.extend_from_slice(&key);
        }
        result
    }

    /// Check if certificate is expired
    pub fn is_expired(&self) -> bool {
        let now = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .expect("Time went backwards")
            .as_secs();
        now >= self.expires_at
    }

    pub(crate) fn valid_at(&self, now: u64) -> bool {
        self.version == 2
            && self.signing_public_key.is_some()
            && self.issued_at <= now
            && now < self.expires_at
    }

    /// Verify a peer's message using the signing key bound to this certificate.
    pub fn verify_signature(&self, signature: &[u8], message: &[u8]) -> bool {
        self.signing_public_key
            .is_some_and(|key| verify_ed25519(&key, message, signature))
    }
}

/// Full device identity including private key material
#[derive(Clone)]
pub struct Identity {
    /// Unique device ID (derived from public key fingerprint)
    pub device_id: DeviceId,
    /// Public certificate for peer verification
    pub certificate: Certificate,
    /// Secret key for signing operations (private!)
    secret_key: SecretKey,
}

impl fmt::Debug for Identity {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Identity")
            .field("certificate", &self.certificate)
            .finish_non_exhaustive()
    }
}

fn verify_ed25519(key: &PublicKey, message: &[u8], signature: &[u8]) -> bool {
    signature::UnparsedPublicKey::new(&signature::ED25519, key)
        .verify(message, signature)
        .is_ok()
}

impl Identity {
    pub(crate) fn keys_match(&self) -> bool {
        let signing = self.secret_key.signing_key();
        self.secret_key.public_key() == self.certificate.public_key
            && self
                .certificate
                .signing_public_key
                .as_ref()
                .map(|key| &key[..])
                == Some(signing.public_key().as_ref())
            && self.device_id == self.certificate.fingerprint_b58()
    }

    /// Generate new random identity for a device
    pub fn generate(device_name: &str) -> Self {
        let secret_key = SecretKey::random();
        let public_key = secret_key.public_key();

        let mut cert = Certificate::new(public_key, device_name.to_string());
        cert.version = 2;
        cert.signing_public_key = Some(
            secret_key
                .signing_key()
                .public_key()
                .as_ref()
                .try_into()
                .expect("32-byte Ed25519 public key"),
        );
        Self::from_keys(secret_key, cert)
    }

    /// Create identity from existing key material (for restore scenarios)
    pub fn from_keys(secret_key: SecretKey, certificate: Certificate) -> Self {
        let device_id = bs58::encode(certificate.fingerprint()).into_string();

        Self {
            device_id,
            certificate,
            secret_key,
        }
    }

    /// Get device ID string
    pub fn id(&self) -> &str {
        &self.device_id
    }

    /// Get certificate fingerprint
    pub fn fingerprint(&self) -> String {
        self.certificate.fingerprint_b58()
    }

    /// Get public key bytes
    pub fn public_key(&self) -> &PublicKey {
        &self.certificate.public_key
    }

    /// Sign a message with this identity's Ed25519 key.
    pub fn sign(&self, message: &[u8]) -> Vec<u8> {
        self.secret_key
            .signing_key()
            .sign(message)
            .as_ref()
            .to_vec()
    }

    /// Verify a message with the peer's Ed25519 signing public key.
    pub fn verify(&self, message: &[u8], signature: &[u8], peer_signing_key: &PublicKey) -> bool {
        verify_ed25519(peer_signing_key, message, signature)
    }

    /// Compute shared secret with peer's public key (X25519)
    pub fn compute_shared_secret(
        &self,
        peer_public_key: &PublicKey,
    ) -> Result<[u8; 32], InvalidPeerKey> {
        let peer_pk = x25519_dalek::PublicKey::from(*peer_public_key);
        let shared = self.secret_key.0.diffie_hellman(&peer_pk);
        if shared.was_contributory() {
            Ok(shared.to_bytes())
        } else {
            Err(InvalidPeerKey)
        }
    }

    /// Derive symmetric key from shared secret
    pub fn derive_symmetric_key(
        &self,
        peer_public_key: &PublicKey,
        context: &[u8],
    ) -> Result<Vec<u8>, InvalidPeerKey> {
        let shared_secret = self.compute_shared_secret(peer_public_key)?;
        let mut hasher = blake3::Hasher::new_keyed(&shared_secret);
        hasher.update(context);

        Ok(hasher.finalize().as_bytes().to_vec())
    }

    /// Get certificate reference
    pub fn certificate(&self) -> &Certificate {
        &self.certificate
    }
}

impl PartialEq for Identity {
    fn eq(&self, other: &Self) -> bool {
        self.device_id == other.device_id
    }
}

impl Eq for Identity {}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_identity_generation() {
        let identity = Identity::generate("TestDevice");

        assert!(!identity.device_id.is_empty());
        assert_eq!(
            cd_proto::decode_fingerprint(identity.id()).unwrap(),
            identity.certificate.fingerprint()
        );
        assert_eq!(identity.certificate.public_key.len(), 32);
        assert_eq!(identity.certificate.device_name, "TestDevice");
        assert!(!identity.certificate.is_expired());
    }

    #[test]
    fn test_certificate_fingerprint() {
        let identity_a = Identity::generate("Alice");
        let identity_b = Identity::generate("Bob");

        let fp_a = identity_a.fingerprint();
        let fp_b = identity_b.fingerprint();

        assert_ne!(
            fp_a, fp_b,
            "Different devices must have different fingerprints"
        );
    }

    #[test]
    fn test_shared_secret_computation() {
        let identity_a = Identity::generate("Alice");
        let identity_b = Identity::generate("Bob");

        let shared_ab = identity_a
            .compute_shared_secret(identity_b.public_key())
            .unwrap();
        let shared_ba = identity_b
            .compute_shared_secret(identity_a.public_key())
            .unwrap();

        assert_eq!(shared_ab, shared_ba, "Shared secret must be symmetric");
    }

    #[test]
    fn test_derive_symmetric_key() {
        let identity = Identity::generate("Test");
        let peer = Identity::generate("Peer");

        let key1 = identity
            .derive_symmetric_key(peer.public_key(), b"context1")
            .unwrap();
        let key2 = identity
            .derive_symmetric_key(peer.public_key(), b"context2")
            .unwrap();

        assert_ne!(
            key1, key2,
            "Different contexts should produce different keys"
        );
        assert!(identity
            .derive_symmetric_key(&[0; 32], b"context1")
            .is_err());
    }

    #[test]
    fn signature_is_bound_to_the_certificate_and_message() {
        let alice = Identity::generate("Alice");
        let bob = Identity::generate("Bob");
        let message = b"pairing confirmation";
        let signature = alice.sign(message);
        assert!(alice.certificate.verify_signature(&signature, message));
        assert!(bob.verify(
            message,
            &signature,
            &alice.certificate.signing_public_key.unwrap()
        ));
        assert!(!bob.certificate.verify_signature(&signature, message));
        assert!(!alice
            .certificate
            .verify_signature(&signature, b"other message"));
        let legacy = Certificate::new(*alice.public_key(), "legacy".into());
        assert!(!legacy.verify_signature(&signature, message));
    }
}
