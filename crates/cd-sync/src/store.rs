//! Store module re-export from cd-store
//!
//! Provides persistent storage for device whitelists.

pub use cd_store::Store;
pub use cd_store::StoreConfig;
pub type InMemoryStore = cd_store::InMemoryStore;
