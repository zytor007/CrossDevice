//! Identity and certificate management types
//!
//! Defines the cryptographic identity structure for CrossDevice devices.

use crate::control::SasCode;
use serde::{Deserialize, Serialize};

/// Device identifier (base58 encoded)
pub type DeviceId = String;

/// Certificate fingerprint (BLAKE3 hash, 32 bytes, base58 encoded)
pub type CertFingerprint = String;

#[derive(Debug, thiserror::Error)]
pub enum FingerprintError {
    #[error("invalid base58 fingerprint: {0}")]
    Encoding(#[from] bs58::decode::Error),
    #[error("fingerprint must decode to 32 bytes")]
    Length,
}

pub fn decode_fingerprint(encoded: &str) -> Result<[u8; 32], FingerprintError> {
    let mut bytes = [0; 32];
    if bs58::decode(encoded).onto(&mut bytes[..])? != bytes.len() {
        return Err(FingerprintError::Length);
    }
    Ok(bytes)
}

/// Both participants hash the same ordered pair of 32-byte identifiers and nonce.
pub fn sas_input(first: &[u8; 32], second: &[u8; 32], nonce: &[u8; 32]) -> Vec<u8> {
    let (low, high) = if first <= second {
        (first, second)
    } else {
        (second, first)
    };
    let mut input = Vec::with_capacity(96);
    input.extend_from_slice(low);
    input.extend_from_slice(high);
    input.extend_from_slice(nonce);
    input
}

pub fn sas_code(input: &[u8]) -> SasCode {
    let hash = blake3::hash(input);
    let bytes = hash.as_bytes();
    let code = u32::from_be_bytes([bytes[0], bytes[1], bytes[2], bytes[3]]) % 1_000_000;
    format!("{code:06}")
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Certificate {
    /// Public key (X25519 format)
    pub public_key: [u8; 32],
    /// Device name for display
    pub device_name: String,
    /// Certificate validity period
    pub expires_at: u64,
}

impl Certificate {
    pub fn new(public_key: [u8; 32], device_name: String) -> Self {
        use std::time::{SystemTime, UNIX_EPOCH};
        let expires_at = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .expect("Time went backwards")
            .as_secs()
            + 31536000; // 1 year validity

        Self {
            public_key,
            device_name,
            expires_at,
        }
    }

    /// Generate fingerprint from certificate data
    pub fn fingerprint(&self) -> [u8; 32] {
        blake3::hash(&self.serialize()).into()
    }

    /// Serialize certificate for signing
    pub fn serialize(&self) -> Vec<u8> {
        bincode::serialize(self).expect("Serialize certificate")
    }

    /// Check if certificate is expired
    pub fn is_expired(&self) -> bool {
        let now = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .expect("Time went backwards")
            .as_secs();
        now > self.expires_at
    }
}

/// Public identity used in protocol messages. Transport owns private key material.
#[derive(Debug, Clone)]
pub struct Identity {
    /// Unique device ID (derived from public key)
    pub device_id: DeviceId,
    /// Certificate for peer verification
    pub certificate: Certificate,
}

impl Identity {
    /// Generate new random identity for a device
    pub fn generate(device_name: &str) -> Self {
        let secret = x25519_dalek::EphemeralSecret::random_from_rng(rand::rngs::OsRng);
        let public_key = x25519_dalek::PublicKey::from(&secret);

        let cert = Certificate::new(*public_key.as_bytes(), device_name.to_string());
        let device_id = bs58::encode(cert.fingerprint()).into_string();

        Self {
            device_id,
            certificate: cert,
        }
    }

    /// Get public key bytes for certificate
    pub fn public_key(&self) -> &[u8; 32] {
        &self.certificate.public_key
    }

    /// Get certificate fingerprint
    pub fn fingerprint(&self) -> String {
        bs58::encode(self.certificate.fingerprint()).into_string()
    }

    /// Compute SAS input with sorted public keys
    pub fn compute_sas_input(&self, peer_public_key: &[u8; 32], nonce: &[u8; 32]) -> Vec<u8> {
        sas_input(self.public_key(), peer_public_key, nonce)
    }

    /// Compute SAS code (6 digits) from sorted public keys and nonce
    pub fn compute_sas_code(&self, peer_public_key: &[u8; 32], nonce: &[u8; 32]) -> String {
        sas_code(&self.compute_sas_input(peer_public_key, nonce))
    }
}

impl PartialEq for Identity {
    fn eq(&self, other: &Self) -> bool {
        self.device_id == other.device_id
    }
}

impl Eq for Identity {}
