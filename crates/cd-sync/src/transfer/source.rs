//! A digest describes the bytes we read. It cannot detect a later write to a
//! block already sent or an editor replacing the path with a different file.
use super::*;

const CHANGED: TransferError = TransferError::Invalid("source changed during transfer");

#[derive(PartialEq)]
pub(super) struct Snapshot {
    pub(super) length: u64,
    modified: Option<std::time::SystemTime>,
    #[cfg(unix)]
    identity: (u64, u64, i64, i64),
    #[cfg(windows)]
    identity: (u32, u32, u32, u32, u32),
}

impl Snapshot {
    pub async fn capture(file: &File) -> Result<Self> {
        let meta = file.metadata().await?;
        if !meta.is_file() {
            return Err(CHANGED);
        }
        #[cfg(windows)]
        let identity = {
            use std::os::windows::io::AsRawHandle;
            use windows_sys::Win32::Storage::FileSystem::{
                GetFileInformationByHandle, BY_HANDLE_FILE_INFORMATION,
            };
            let mut info = BY_HANDLE_FILE_INFORMATION::default();
            // SAFETY: the borrowed file owns this live handle throughout the call.
            if unsafe { GetFileInformationByHandle(file.as_raw_handle(), &mut info) } == 0 {
                return Err(io::Error::last_os_error().into());
            }
            (
                info.dwVolumeSerialNumber,
                info.nFileIndexHigh,
                info.nFileIndexLow,
                info.ftCreationTime.dwHighDateTime,
                info.ftCreationTime.dwLowDateTime,
            )
        };
        Ok(Self {
            length: meta.len(),
            modified: meta.modified().ok(),
            #[cfg(unix)]
            identity: Self::identity(&meta),
            #[cfg(windows)]
            identity,
        })
    }

    #[cfg(unix)]
    fn identity(meta: &std::fs::Metadata) -> (u64, u64, i64, i64) {
        use std::os::unix::fs::MetadataExt;
        (meta.dev(), meta.ino(), meta.ctime(), meta.ctime_nsec())
    }

    pub async fn verify(&self, path: &Path) -> Result<()> {
        // On Unix stat the path without opening a replacement FIFO or device.
        #[cfg(unix)]
        let unchanged = tokio::fs::metadata(path).await.is_ok_and(|meta| {
            meta.is_file()
                && self.identity == Self::identity(&meta)
                && self.length == meta.len()
                && self.modified == meta.modified().ok()
        });
        #[cfg(not(unix))]
        let unchanged = {
            let current = File::open(path).await.map_err(|_| CHANGED)?;
            Self::capture(&current).await? == *self
        };
        if !unchanged {
            return Err(CHANGED);
        }
        Ok(())
    }
}
