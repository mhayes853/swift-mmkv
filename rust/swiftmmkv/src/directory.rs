use std::path::{Path, PathBuf};

use swiftmmkv_sys as raw;

use crate::config::{Config, Mode};
use crate::error::{Error, Result};
use crate::ffi_util::{assert_abi_version, check_abi_version, path_to_cstring, to_cstring};

/// A directory of MMKV stores, supporting inspection, removal, and backup without opening stores.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct Directory {
    path: PathBuf,
}

impl Directory {
    /// Creates a handle for the store directory at `path`.
    pub fn new(path: impl Into<PathBuf>) -> Self {
        Self { path: path.into() }
    }

    /// Returns the directory path.
    pub fn path(&self) -> &Path {
        &self.path
    }

    /// Creates a [`Config`] targeting this directory with the given [`Mode`].
    ///
    /// Pass the resulting configuration to [`Store::open`](crate::Store::open).
    pub fn config(&self, mode: Mode) -> Config {
        Config::new(&self.path, mode)
    }

    /// Returns whether this directory holds a store with identifier `id`.
    pub fn contains_store(&self, id: &str) -> bool {
        assert_abi_version();
        let Ok(c_dir) = path_to_cstring(&self.path) else {
            return false;
        };
        let Some(c_id) = to_cstring(id) else {
            return false;
        };
        unsafe { raw::swiftmmkv_directory_contains_store(c_dir.as_ptr(), c_id.as_ptr()) }
    }

    /// Returns whether the store with identifier `id` has files matching their checksum.
    pub fn is_store_valid(&self, id: &str) -> bool {
        assert_abi_version();
        let Ok(c_dir) = path_to_cstring(&self.path) else {
            return false;
        };
        let Some(c_id) = to_cstring(id) else {
            return false;
        };
        unsafe { raw::swiftmmkv_directory_is_store_valid(c_dir.as_ptr(), c_id.as_ptr()) }
    }

    /// Deletes the files of store `id`, returning whether there were any files to remove.
    ///
    /// Fails with [`Error::StoreIsOpen`] if the store is currently open in this process.
    pub fn remove_store(&self, id: &str) -> Result<bool> {
        check_abi_version()?;
        let c_dir = path_to_cstring(&self.path)?;
        let c_id = to_cstring(id).ok_or(Error::InvalidString)?;
        let mut removed = false;
        let status = unsafe {
            raw::swiftmmkv_directory_remove_store(c_dir.as_ptr(), c_id.as_ptr(), &mut removed)
        };
        Error::from_status(status)?;
        Ok(removed)
    }

    /// Deletes the files of every store in this directory, returning the number removed.
    ///
    /// Stores that are open in this process are left alone and reported with
    /// [`Error::StoresAreOpen`], which carries the count of closed stores that were removed.
    pub fn remove_all_stores(&self) -> Result<usize> {
        check_abi_version()?;
        let c_dir = path_to_cstring(&self.path)?;
        let mut count: usize = 0;
        let status =
            unsafe { raw::swiftmmkv_directory_remove_all_stores(c_dir.as_ptr(), &mut count) };
        Error::from_status_with_count(status, count)?;
        Ok(count)
    }

    /// Copies the files of store `id` into `backup_dir`, returning whether the store existed.
    pub fn back_up_store(&self, id: &str, backup_dir: impl AsRef<Path>) -> Result<bool> {
        check_abi_version()?;
        let c_dir = path_to_cstring(&self.path)?;
        let c_id = to_cstring(id).ok_or(Error::InvalidString)?;
        let c_backup = path_to_cstring(backup_dir.as_ref())?;
        let mut backed_up = false;
        let status = unsafe {
            raw::swiftmmkv_directory_back_up_store(
                c_dir.as_ptr(),
                c_id.as_ptr(),
                c_backup.as_ptr(),
                &mut backed_up,
            )
        };
        Error::from_status(status)?;
        Ok(backed_up)
    }

    /// Copies every store in this directory into `backup_dir`, returning the number backed up.
    ///
    /// On partial failure, returns [`Error::StoresNotBackedUp`] with the count that succeeded.
    pub fn back_up_all_stores(&self, backup_dir: impl AsRef<Path>) -> Result<usize> {
        check_abi_version()?;
        let c_dir = path_to_cstring(&self.path)?;
        let c_backup = path_to_cstring(backup_dir.as_ref())?;
        let mut count: usize = 0;
        let status = unsafe {
            raw::swiftmmkv_directory_back_up_all_stores(
                c_dir.as_ptr(),
                c_backup.as_ptr(),
                &mut count,
            )
        };
        Error::from_status_with_count(status, count)?;
        Ok(count)
    }

    /// Overwrites store `id` with its copy in `backup_dir`, returning whether `backup_dir` held one.
    pub fn restore_store(&self, id: &str, backup_dir: impl AsRef<Path>) -> Result<bool> {
        check_abi_version()?;
        let c_dir = path_to_cstring(&self.path)?;
        let c_id = to_cstring(id).ok_or(Error::InvalidString)?;
        let c_backup = path_to_cstring(backup_dir.as_ref())?;
        let mut restored = false;
        let status = unsafe {
            raw::swiftmmkv_directory_restore_store(
                c_dir.as_ptr(),
                c_id.as_ptr(),
                c_backup.as_ptr(),
                &mut restored,
            )
        };
        Error::from_status(status)?;
        Ok(restored)
    }

    /// Overwrites stores in this directory with their copies in `backup_dir`, returning the
    /// number restored.
    ///
    /// On partial failure, returns [`Error::StoresNotRestored`] with the count that succeeded.
    pub fn restore_all_stores(&self, backup_dir: impl AsRef<Path>) -> Result<usize> {
        check_abi_version()?;
        let c_dir = path_to_cstring(&self.path)?;
        let c_backup = path_to_cstring(backup_dir.as_ref())?;
        let mut count: usize = 0;
        let status = unsafe {
            raw::swiftmmkv_directory_restore_all_stores(
                c_dir.as_ptr(),
                c_backup.as_ptr(),
                &mut count,
            )
        };
        Error::from_status_with_count(status, count)?;
        Ok(count)
    }
}

impl From<PathBuf> for Directory {
    fn from(path: PathBuf) -> Self {
        Self::new(path)
    }
}

impl From<&Path> for Directory {
    fn from(path: &Path) -> Self {
        Self::new(path)
    }
}

impl From<&str> for Directory {
    fn from(path: &str) -> Self {
        Self::new(path)
    }
}
