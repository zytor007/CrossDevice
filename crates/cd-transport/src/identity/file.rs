use super::{Certificate, Identity, SecretKey};
use serde::{Deserialize, Serialize};
use std::fs::{DirBuilder, OpenOptions};
use std::io::{self, Read};
use std::path::Path;
use std::time::{SystemTime, UNIX_EPOCH};
use tempfile::NamedTempFile;

const MAX_IDENTITY_BYTES: u64 = 64 * 1024;

#[derive(Debug, thiserror::Error)]
pub enum IdentityFileError {
    #[error("device identity I/O: {0}")]
    Io(#[from] io::Error),
    #[error("invalid or expired device identity")]
    Invalid,
    #[error("identity file must be a private regular file")]
    Permissions,
}

#[derive(Serialize, Deserialize)]
struct Record {
    version: u8,
    certificate: Certificate,
    fingerprint: String,
    secret: [u8; 32],
}

impl Identity {
    /// Load the existing device identity, or atomically publish the first identity at this path.
    pub fn load_or_create(path: impl AsRef<Path>, name: &str) -> Result<Self, IdentityFileError> {
        let path = path.as_ref();
        match Self::read_identity(path) {
            Err(IdentityFileError::Io(error)) if error.kind() == io::ErrorKind::NotFound => {}
            other => return other,
        }
        let parent = path
            .parent()
            .filter(|p| !p.as_os_str().is_empty())
            .unwrap_or(Path::new("."));
        let mut dirs = DirBuilder::new();
        dirs.recursive(true);
        #[cfg(unix)]
        std::os::unix::fs::DirBuilderExt::mode(&mut dirs, 0o700);
        dirs.create(parent)?;

        let identity = Self::generate(name);
        let record = Record {
            version: 1,
            certificate: identity.certificate.clone(),
            fingerprint: identity.fingerprint(),
            secret: identity.secret_key.0.to_bytes(),
        };
        let mut file = NamedTempFile::new_in(parent)?;
        serde_json::to_writer(file.as_file_mut(), &record).map_err(io::Error::other)?;
        if file.as_file().metadata()?.len() > MAX_IDENTITY_BYTES {
            return Err(IdentityFileError::Invalid);
        }
        file.as_file().sync_all()?;
        match file.persist_noclobber(path) {
            Ok(_) => {
                #[cfg(unix)]
                std::fs::File::open(parent)?.sync_all()?;
                Ok(identity)
            }
            Err(e) if e.error.kind() == io::ErrorKind::AlreadyExists => Self::read_identity(path),
            Err(e) => Err(e.error.into()),
        }
    }

    fn read_identity(path: &Path) -> Result<Self, IdentityFileError> {
        let mut options = OpenOptions::new();
        options.read(true);
        #[cfg(unix)]
        std::os::unix::fs::OpenOptionsExt::custom_flags(
            &mut options,
            libc::O_NOFOLLOW | libc::O_NONBLOCK,
        );
        let file = options.open(path)?;
        let meta = file.metadata()?;
        if !meta.is_file() {
            return Err(IdentityFileError::Permissions);
        }
        #[cfg(unix)]
        if std::os::unix::fs::PermissionsExt::mode(&meta.permissions()) & 0o077 != 0 {
            return Err(IdentityFileError::Permissions);
        }
        let mut bytes = Vec::new();
        file.take(MAX_IDENTITY_BYTES + 1).read_to_end(&mut bytes)?;
        if bytes.len() as u64 > MAX_IDENTITY_BYTES {
            return Err(IdentityFileError::Invalid);
        }
        let record: Record =
            serde_json::from_slice(&bytes).map_err(|_| IdentityFileError::Invalid)?;
        let identity = Self::from_keys(SecretKey(record.secret.into()), record.certificate);
        let now = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_secs();
        if record.version != 1
            || record.fingerprint != identity.id()
            || !identity.keys_match()
            || !identity.certificate.valid_at(now)
        {
            return Err(IdentityFileError::Invalid);
        }
        Ok(identity)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn simultaneous_first_open_publishes_one_private_identity() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("profile/identity.json");
        let start = std::sync::Barrier::new(4);
        let ids = std::thread::scope(|scope| {
            let handles: Vec<_> = (0..4)
                .map(|_| {
                    scope.spawn(|| {
                        start.wait();
                        Identity::load_or_create(&path, "device")
                            .unwrap()
                            .fingerprint()
                    })
                })
                .collect();
            handles
                .into_iter()
                .map(|t| t.join().unwrap())
                .collect::<Vec<_>>()
        });
        assert!(ids.iter().all(|fp| fp == &ids[0]));
        let reloaded = Identity::load_or_create(&path, "new label").unwrap();
        assert_eq!(reloaded.fingerprint(), ids[0]);
        assert_eq!(reloaded.certificate.device_name, "device");
        #[cfg(unix)]
        assert_eq!(
            std::os::unix::fs::PermissionsExt::mode(&path.metadata().unwrap().permissions())
                & 0o777,
            0o600
        );
    }

    #[test]
    fn a_damaged_identity_is_never_replaced() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("identity.json");
        Identity::load_or_create(&path, "one").unwrap();
        let mut record: Record = serde_json::from_slice(&std::fs::read(&path).unwrap()).unwrap();
        record.secret[16] ^= 1;
        let damaged = serde_json::to_vec(&record).unwrap();
        std::fs::write(&path, &damaged).unwrap();
        assert!(matches!(
            Identity::load_or_create(&path, "two"),
            Err(IdentityFileError::Invalid)
        ));
        assert_eq!(std::fs::read(path).unwrap(), damaged);
    }
}
