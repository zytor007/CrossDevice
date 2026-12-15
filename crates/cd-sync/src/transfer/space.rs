//! Best-effort capacity check before acknowledging an offer. Quotas, other
//! writers and compression can change the result, so writes still handle ENOSPC.
use super::{Result, TransferError};
use std::path::Path;

#[cfg(unix)]
fn volume(path: &Path) -> Option<(u64, u64)> {
    use std::os::unix::fs::MetadataExt;
    let stat = rustix::fs::statvfs(path).ok()?;
    let unit = if stat.f_frsize == 0 {
        stat.f_bsize
    } else {
        stat.f_frsize
    };
    Some((
        path.metadata().ok()?.dev(),
        stat.f_bavail.saturating_mul(unit),
    ))
}

#[cfg(windows)]
fn volume(path: &Path) -> Option<(Vec<u16>, u64)> {
    use std::os::windows::ffi::OsStrExt;
    use windows_sys::Win32::Storage::FileSystem::{GetDiskFreeSpaceExW, GetVolumePathNameW};
    let path = path.canonicalize().ok()?;
    let path: Vec<u16> = path.as_os_str().encode_wide().chain([0]).collect();
    let mut mount = vec![0u16; 32768];
    let mut available = 0;
    // SAFETY: path is NUL-terminated. mount and available are writable for
    // the entire call. The two unused optional outputs can be null.
    unsafe {
        if GetDiskFreeSpaceExW(
            path.as_ptr(),
            &mut available,
            std::ptr::null_mut(),
            std::ptr::null_mut(),
        ) == 0
            || GetVolumePathNameW(path.as_ptr(), mount.as_mut_ptr(), mount.len() as u32) == 0
        {
            return None;
        }
    }
    mount.truncate(mount.iter().position(|c| *c == 0)?);
    Some((mount, available))
}

#[cfg(not(any(unix, windows)))]
fn volume(_: &Path) -> Option<((), u64)> {
    None
}

fn enough<T: Eq>(
    dest: Option<(T, u64)>,
    staging: Option<(T, u64)>,
    bytes: u64,
    remaining: u64,
) -> bool {
    if let Some((id, free)) = &dest {
        if *free < bytes {
            return false;
        }
        if let Some((other, avail)) = &staging {
            if other == id {
                return (*free).min(*avail) >= bytes.saturating_add(remaining);
            }
        }
    }
    staging.is_none_or(|(_, free)| free >= remaining)
}

pub(super) fn check(inbox: &Path, bytes: u64, partial: Option<(&Path, u64)>) -> Result<()> {
    let staging = partial.and_then(|(dir, _)| volume(dir));
    let remaining = partial.map_or(0, |(_, offset)| bytes.saturating_sub(offset));
    if !enough(volume(inbox), staging, bytes, remaining) {
        return Err(TransferError::Invalid("insufficient disk space"));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_charge_remaining_blocks_and_final_copy_on_each_volume() {
        let dest = Some((1, 120));
        assert!(enough(dest, None, 120, 0));
        assert!(!enough(dest, None, 121, 0));
        assert!(enough(dest, dest, 100, 20));
        assert!(!enough(dest, dest, 100, 21));
        assert!(enough(dest, Some((2, 80)), 100, 80));
        assert!(!enough(dest, Some((2, 79)), 100, 80));
        assert!(!enough(None, Some((2, 79)), 100, 80));
        assert!(enough::<u8>(None, None, 100, 80));
        let dir = tempfile::tempdir().unwrap();
        assert!(volume(dir.path()).is_some());
        assert!(check(dir.path(), u64::MAX, None).is_err());
    }
}
