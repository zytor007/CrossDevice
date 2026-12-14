//! Store implementation for persistent device management
//!
//! Provides thread-safe storage with optional disk persistence.

use crate::WhitelistEntry;
use parking_lot::RwLock;
use std::borrow::Cow;
use std::collections::HashSet;
use std::fs::{File, OpenOptions};
use std::io::{self, Write};
use std::path::Path;
use std::sync::Arc;
use std::time::{SystemTime, UNIX_EPOCH};

/// Store configuration
#[derive(Debug, Clone)]
pub struct StoreConfig {
    /// Path to persistence file (None for memory-only)
    pub persistence_path: Option<String>,
    /// Whether to auto-save on changes
    pub auto_save: bool,
}

impl Default for StoreConfig {
    fn default() -> Self {
        Self {
            persistence_path: None,
            auto_save: true,
        }
    }
}

/// Error type for store operations
#[derive(Debug, Clone, thiserror::Error)]
pub enum StoreError {
    #[error("I/O error: {0}")]
    IoError(String),

    #[error("Serialization error: {0}")]
    SerdeError(String),

    #[error("Lock poisoned: {0}")]
    PoisonError(String),

    #[error("File not found: {0}")]
    NotFound(String),

    #[error("Corrupt data: {0}")]
    CorruptData(String),
}

pub type Result<T> = std::result::Result<T, StoreError>;

impl From<io::Error> for StoreError {
    fn from(error: io::Error) -> Self {
        match error.kind() {
            io::ErrorKind::NotFound => Self::NotFound(error.to_string()),
            _ => Self::IoError(error.to_string()),
        }
    }
}

/// Cloned handles share one whitelist, history and persistence lock.
#[derive(Debug, Clone)]
pub struct Store {
    config: StoreConfig,
    inner: Arc<RwLock<StoreInner>>,
}

#[derive(Debug, Default)]
struct StoreInner {
    peers: HashSet<String>,
    history: Vec<WhitelistEntry>,
    dirty: bool,
    // An explicit import from a different file is a local snapshot until saved.
    imported: bool,
    // Keep an unreadable existing whitelist intact until explicitly reloaded.
    load_error: Option<StoreError>,
}

impl Store {
    pub fn new() -> Self {
        Self::with_config(StoreConfig::default())
    }

    pub fn with_config(config: StoreConfig) -> Self {
        let store = Self {
            config,
            inner: Default::default(),
        };
        if let Some(path) = &store.config.persistence_path {
            match store.load_from_file(path) {
                Ok(()) | Err(StoreError::NotFound(_)) => {}
                Err(error) => store.inner.write().load_error = Some(error),
            }
        }
        store
    }

    pub fn add_whitelisted_peer(&self, fingerprint: &str) -> Result<()> {
        self.insert_whitelisted_peer(fingerprint).map(|_| ())
    }

    /// Returns true only to the caller that first admitted this peer.
    pub fn insert_whitelisted_peer(&self, fingerprint: &str) -> Result<bool> {
        let mut state = self.inner.write();
        let inserted =
            self.update_peers(&mut state, |peers| peers.insert(fingerprint.to_owned()))?;
        if inserted {
            state.history.push(WhitelistEntry {
                peer_fingerprint: fingerprint.to_owned(),
                paired_at: SystemTime::now()
                    .duration_since(UNIX_EPOCH)
                    .unwrap_or_default()
                    .as_secs(),
                session_key_id: None,
            });
        }
        Ok(inserted)
    }

    pub fn is_whitelisted(&self, fingerprint: &str) -> bool {
        self.current_peers(&self.inner.read())
            .is_ok_and(|peers| peers.contains(fingerprint))
    }

    pub fn remove_whitelisted_peer(&self, fingerprint: &str) -> Result<()> {
        self.update_peers(&mut self.inner.write(), |peers| peers.remove(fingerprint))?;
        Ok(())
    }

    pub fn load_whitelisted_peers(&self) -> Result<Vec<String>> {
        let state = self.inner.read();
        Ok(self.current_peers(&state)?.iter().cloned().collect())
    }

    fn autosave_path(&self) -> Option<&Path> {
        self.config
            .persistence_path
            .as_deref()
            .filter(|_| self.config.auto_save)
            .map(Path::new)
    }

    fn current_peers<'a>(&self, state: &'a StoreInner) -> Result<Cow<'a, HashSet<String>>> {
        if let Some(error) = &state.load_error {
            return Err(error.clone());
        }
        if let Some(path) = self.autosave_path().filter(|_| !state.imported) {
            return match Self::read_file(path) {
                Ok(peers) => Ok(Cow::Owned(peers)),
                Err(StoreError::NotFound(_)) => Ok(Cow::Owned(HashSet::new())),
                Err(error) => Err(error),
            };
        }
        Ok(Cow::Borrowed(&state.peers))
    }

    fn read_file(path: &Path) -> Result<HashSet<String>> {
        serde_json::from_slice(&std::fs::read(path)?)
            .map_err(|e| StoreError::CorruptData(e.to_string()))
    }

    fn parent(path: &Path) -> &Path {
        path.parent()
            .filter(|p| !p.as_os_str().is_empty())
            .unwrap_or(Path::new("."))
    }

    // The whitelist is replaced by rename. Lock a stable sibling, not the old inode.
    fn lock_file(path: &Path) -> Result<File> {
        std::fs::create_dir_all(Self::parent(path))?;
        let mut name = path.as_os_str().to_owned();
        name.push(".lock");
        let lock = OpenOptions::new()
            .read(true)
            .write(true)
            .create(true)
            .truncate(false)
            .open(name)?;
        lock.lock()?;
        Ok(lock)
    }

    pub fn get_pairing_history(&self) -> Vec<WhitelistEntry> {
        self.inner.read().history.clone()
    }

    pub fn clear_whitelist(&self) -> Result<()> {
        self.update_peers(&mut self.inner.write(), |peers| {
            let changed = !peers.is_empty();
            peers.clear();
            changed
        })?;
        Ok(())
    }

    fn update_peers(
        &self,
        state: &mut StoreInner,
        change: impl FnOnce(&mut HashSet<String>) -> bool,
    ) -> Result<bool> {
        if let Some(error) = &state.load_error {
            return Err(error.clone());
        }
        if let Some(path) = self.autosave_path() {
            // Publish to readers only once the matching file has been committed.
            let _lock = Self::lock_file(path)?;
            let mut peers = self.current_peers(state)?.into_owned();
            if !change(&mut peers) {
                return Ok(false);
            }
            Self::write_file(path, &peers)?;
            state.peers = peers;
            state.dirty = false;
            state.imported = false;
        } else {
            if !change(&mut state.peers) {
                return Ok(false);
            }
            state.dirty = true;
        }
        Ok(true)
    }

    fn write_file(path: &Path, peers: &HashSet<String>) -> Result<()> {
        let parent = Self::parent(path);
        let mut file = tempfile::NamedTempFile::new_in(parent)?;
        let json =
            serde_json::to_vec_pretty(peers).map_err(|e| StoreError::SerdeError(e.to_string()))?;
        file.write_all(&json)?;
        file.as_file().sync_all()?;
        file.persist(path).map_err(|error| error.error)?;
        Ok(())
    }

    pub fn save_to_file<P: AsRef<Path>>(&self, path: P) -> Result<()> {
        let mut state = self.inner.write();
        if let Some(error) = &state.load_error {
            return Err(error.clone());
        }
        let path = path.as_ref();
        let _lock = Self::lock_file(path)?;
        Self::write_file(path, self.current_peers(&state)?.as_ref())?;
        if self
            .config
            .persistence_path
            .as_deref()
            .is_none_or(|target| Path::new(target) == path)
        {
            state.dirty = false;
            state.imported = false;
        }
        Ok(())
    }

    pub fn load_from_file<P: AsRef<Path>>(&self, path: P) -> Result<()> {
        let mut state = self.inner.write();
        let path = path.as_ref();
        state.peers = Self::read_file(path)?;
        state.imported = self.autosave_path().is_some_and(|target| target != path);
        state.dirty = false;
        state.load_error = None;
        Ok(())
    }

    pub fn mark_dirty(&self) {
        self.inner.write().dirty = true;
    }

    pub fn is_dirty(&self) -> bool {
        self.inner.read().dirty
    }

    pub fn maybe_save(&self) -> Result<()> {
        if let Some(path) = &self.config.persistence_path {
            let mut state = self.inner.write();
            if let Some(error) = &state.load_error {
                return Err(error.clone());
            }
            if state.dirty {
                let path = Path::new(path);
                let _lock = Self::lock_file(path)?;
                Self::write_file(path, self.current_peers(&state)?.as_ref())?;
                state.dirty = false;
                state.imported = false;
            }
        }
        Ok(())
    }

    pub fn whitelist_size(&self) -> usize {
        self.current_peers(&self.inner.read())
            .map(|peers| peers.len())
            .unwrap_or(0)
    }

    pub fn populate_set(&self, set: &mut HashSet<String>) -> Result<()> {
        set.extend(self.load_whitelisted_peers()?);
        Ok(())
    }
}

impl Default for Store {
    fn default() -> Self {
        Self::new()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_basic_operations() {
        let store = Store::new();

        // Test empty state
        assert_eq!(store.whitelist_size(), 0);
        assert!(!store.is_whitelisted("peer1"));

        // Add peer
        store.add_whitelisted_peer("peer1").unwrap();
        assert!(store.is_whitelisted("peer1"));
        assert_eq!(store.whitelist_size(), 1);

        // Add duplicate (should be no-op)
        store.add_whitelisted_peer("peer1").unwrap();
        assert_eq!(store.whitelist_size(), 1);

        // Remove peer
        store.remove_whitelisted_peer("peer1").unwrap();
        assert!(!store.is_whitelisted("peer1"));
        assert_eq!(store.whitelist_size(), 0);
    }

    #[test]
    fn test_multiple_peers() {
        let store = Store::new();

        let peers = vec![
            "abc123".to_string(),
            "def456".to_string(),
            "ghi789".to_string(),
        ];

        for peer in &peers {
            store.add_whitelisted_peer(peer).unwrap();
        }

        assert_eq!(store.whitelist_size(), 3);

        for peer in &peers {
            assert!(store.is_whitelisted(peer));
        }
    }

    #[test]
    fn test_load_whitelist() {
        let store = Store::new();

        store.add_whitelisted_peer("alice").unwrap();
        store.add_whitelisted_peer("bob").unwrap();

        let loaded = store.load_whitelisted_peers().unwrap();
        assert!(loaded.contains(&"alice".to_string()));
        assert!(loaded.contains(&"bob".to_string()));
    }

    #[test]
    fn test_persistence() {
        let temp_dir = tempfile::tempdir().unwrap();
        let store_path = temp_dir.path().join("whitelist.json");

        let store = Store::with_config(StoreConfig {
            persistence_path: Some(store_path.to_string_lossy().to_string()),
            auto_save: true,
        });

        store.add_whitelisted_peer("persistent_peer").unwrap();

        // Verify file was created
        assert!(store_path.exists());

        // Read and validate content
        let content = std::fs::read_to_string(&store_path).unwrap();
        assert!(content.contains("persistent_peer"));
    }

    #[test]
    fn test_clear_whitelist() {
        let store = Store::new();

        store.add_whitelisted_peer("peer1").unwrap();
        store.add_whitelisted_peer("peer2").unwrap();

        store.clear_whitelist().unwrap();

        assert_eq!(store.whitelist_size(), 0);
        assert!(!store.is_whitelisted("peer1"));
        assert!(!store.is_whitelisted("peer2"));
    }

    #[test]
    fn deferred_changes_to_an_existing_whitelist_survive_an_export() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("devices.json");
        std::fs::write(&path, r#"["old-peer"]"#).unwrap();
        let config = StoreConfig {
            persistence_path: Some(path.to_str().unwrap().into()),
            auto_save: false,
        };
        let store = Store::with_config(config.clone());
        assert!(store.is_whitelisted("old-peer"));
        store.remove_whitelisted_peer("old-peer").unwrap();
        store.add_whitelisted_peer("new-peer").unwrap();
        store.save_to_file(dir.path().join("export.json")).unwrap();
        assert!(store.is_dirty());
        assert!(Store::with_config(config.clone()).is_whitelisted("old-peer"));
        store.maybe_save().unwrap();
        assert!(!store.is_dirty());
        let reopened = Store::with_config(config);
        assert!(!reopened.is_whitelisted("old-peer"));
        assert!(reopened.is_whitelisted("new-peer"));
    }

    #[test]
    fn corrupt_file_is_preserved_until_it_can_be_reloaded() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("devices.json");
        std::fs::write(&path, b"[").unwrap();
        let store = Store::with_config(StoreConfig {
            persistence_path: Some(path.to_str().unwrap().into()),
            auto_save: true,
        });
        assert!(matches!(
            store.add_whitelisted_peer("new"),
            Err(StoreError::CorruptData(_))
        ));
        assert!(!store.is_whitelisted("new"));
        assert_eq!(std::fs::read(&path).unwrap(), b"[");
        std::fs::write(&path, b"[]").unwrap();
        store.load_from_file(&path).unwrap();
        store.add_whitelisted_peer("new").unwrap();
    }

    #[test]
    fn concurrent_handles_commit_each_peer_once() {
        let dir = tempfile::tempdir().unwrap();
        let config = StoreConfig {
            persistence_path: Some(dir.path().join("peers.json").to_str().unwrap().into()),
            auto_save: true,
        };
        let store = Store::with_config(config.clone());
        let start = std::sync::Barrier::new(4);
        std::thread::scope(|scope| {
            for index in 0..4 {
                let handle = store.clone();
                let start = &start;
                scope.spawn(move || {
                    start.wait();
                    handle.add_whitelisted_peer("shared").unwrap();
                    handle.add_whitelisted_peer(&index.to_string()).unwrap();
                });
            }
        });
        assert_eq!(store.get_pairing_history().len(), 5);
        assert_eq!(Store::with_config(config).whitelist_size(), 5);
    }

    #[test]
    fn independent_stores_merge_additions_and_observe_revocation() {
        let dir = tempfile::tempdir().unwrap();
        let config = StoreConfig {
            persistence_path: Some(dir.path().join("peers.json").to_str().unwrap().into()),
            auto_save: true,
        };
        let first = Store::with_config(config.clone());
        let second = Store::with_config(config);
        std::thread::scope(|scope| {
            scope.spawn(|| first.add_whitelisted_peer("alice").unwrap());
            scope.spawn(|| second.add_whitelisted_peer("bob").unwrap());
        });
        assert_eq!(first.whitelist_size(), 2);
        second.remove_whitelisted_peer("alice").unwrap();
        first.add_whitelisted_peer("carol").unwrap();
        assert!(!first.is_whitelisted("alice"));
        assert!(second.is_whitelisted("carol"));
    }
}
