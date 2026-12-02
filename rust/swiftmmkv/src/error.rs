use std::ffi::CStr;
use std::fmt;

use swiftmmkv_sys as raw;

/// Convenience result alias using [`Error`].
pub type Result<T, E = Error> = std::result::Result<T, E>;

/// Status codes returned by the SwiftMMKV C interface.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
#[non_exhaustive]
pub enum Status {
    /// The store could not be opened.
    OpenFailed,
    /// The encryption key is empty or longer than its cipher allows.
    InvalidEncryptionKey,
    /// The store could not be re-encrypted.
    RekeyFailed,
    /// The store is open in this process, so its files cannot be removed or replaced.
    StoreIsOpen,
    /// Some stores in the directory are open in this process and were left alone.
    StoresAreOpen,
    /// The directory exists but its contents cannot be listed.
    DirectoryUnreadable,
    /// The store is suspended and turned the operation away.
    StoreIsSuspended,
    /// An argument is invalid or unknown to this version of the interface.
    InvalidArgument,
    /// The store's files could not be copied into the backup directory.
    BackupFailed,
    /// The store could not be overwritten with its copy in the backup directory.
    RestoreFailed,
    /// Some stores could not be backed up; the others were.
    StoresNotBackedUp,
    /// Some stores could not be restored; the others were.
    StoresNotRestored,
    /// The backup copy does not match its checksum.
    BackupInvalid,
    /// The backup directory is the same as the store directory.
    BackupIsStoreDirectory,
    /// The store did not accept a write.
    WriteFailed,
    /// The app group container is unavailable.
    AppGroupContainerUnavailable,
    /// The store's file could not be rewritten without expiries.
    DisableExpiryFailed,
    /// The operation failed in a way this version of the interface has no status for.
    UnknownError,
    /// The store is closed and turns every operation away.
    StoreIsClosed,
    /// A status code introduced by a newer version of the C library.
    Other(i32),
}

impl Status {
    /// Converts a raw `swiftmmkv_status` code into a [`Status`], returning `None` for
    /// `SWIFTMMKV_OK`.
    pub fn from_raw(code: raw::swiftmmkv_status) -> Option<Self> {
        match code {
            raw::SWIFTMMKV_OK => None,
            raw::SWIFTMMKV_OPEN_FAILED => Some(Self::OpenFailed),
            raw::SWIFTMMKV_INVALID_ENCRYPTION_KEY => Some(Self::InvalidEncryptionKey),
            raw::SWIFTMMKV_REKEY_FAILED => Some(Self::RekeyFailed),
            raw::SWIFTMMKV_STORE_IS_OPEN => Some(Self::StoreIsOpen),
            raw::SWIFTMMKV_STORES_ARE_OPEN => Some(Self::StoresAreOpen),
            raw::SWIFTMMKV_DIRECTORY_UNREADABLE => Some(Self::DirectoryUnreadable),
            raw::SWIFTMMKV_STORE_IS_SUSPENDED => Some(Self::StoreIsSuspended),
            raw::SWIFTMMKV_INVALID_ARGUMENT => Some(Self::InvalidArgument),
            raw::SWIFTMMKV_BACKUP_FAILED => Some(Self::BackupFailed),
            raw::SWIFTMMKV_RESTORE_FAILED => Some(Self::RestoreFailed),
            raw::SWIFTMMKV_STORES_NOT_BACKED_UP => Some(Self::StoresNotBackedUp),
            raw::SWIFTMMKV_STORES_NOT_RESTORED => Some(Self::StoresNotRestored),
            raw::SWIFTMMKV_BACKUP_INVALID => Some(Self::BackupInvalid),
            raw::SWIFTMMKV_BACKUP_IS_STORE_DIRECTORY => Some(Self::BackupIsStoreDirectory),
            raw::SWIFTMMKV_WRITE_FAILED => Some(Self::WriteFailed),
            raw::SWIFTMMKV_APP_GROUP_CONTAINER_UNAVAILABLE => {
                Some(Self::AppGroupContainerUnavailable)
            }
            raw::SWIFTMMKV_DISABLE_EXPIRY_FAILED => Some(Self::DisableExpiryFailed),
            raw::SWIFTMMKV_UNKNOWN_ERROR => Some(Self::UnknownError),
            raw::SWIFTMMKV_STORE_IS_CLOSED => Some(Self::StoreIsClosed),
            other => Some(Self::Other(other)),
        }
    }

    /// Returns the raw C `swiftmmkv_status` integer code.
    pub const fn as_raw(self) -> raw::swiftmmkv_status {
        match self {
            Self::OpenFailed => raw::SWIFTMMKV_OPEN_FAILED,
            Self::InvalidEncryptionKey => raw::SWIFTMMKV_INVALID_ENCRYPTION_KEY,
            Self::RekeyFailed => raw::SWIFTMMKV_REKEY_FAILED,
            Self::StoreIsOpen => raw::SWIFTMMKV_STORE_IS_OPEN,
            Self::StoresAreOpen => raw::SWIFTMMKV_STORES_ARE_OPEN,
            Self::DirectoryUnreadable => raw::SWIFTMMKV_DIRECTORY_UNREADABLE,
            Self::StoreIsSuspended => raw::SWIFTMMKV_STORE_IS_SUSPENDED,
            Self::InvalidArgument => raw::SWIFTMMKV_INVALID_ARGUMENT,
            Self::BackupFailed => raw::SWIFTMMKV_BACKUP_FAILED,
            Self::RestoreFailed => raw::SWIFTMMKV_RESTORE_FAILED,
            Self::StoresNotBackedUp => raw::SWIFTMMKV_STORES_NOT_BACKED_UP,
            Self::StoresNotRestored => raw::SWIFTMMKV_STORES_NOT_RESTORED,
            Self::BackupInvalid => raw::SWIFTMMKV_BACKUP_INVALID,
            Self::BackupIsStoreDirectory => raw::SWIFTMMKV_BACKUP_IS_STORE_DIRECTORY,
            Self::WriteFailed => raw::SWIFTMMKV_WRITE_FAILED,
            Self::AppGroupContainerUnavailable => raw::SWIFTMMKV_APP_GROUP_CONTAINER_UNAVAILABLE,
            Self::DisableExpiryFailed => raw::SWIFTMMKV_DISABLE_EXPIRY_FAILED,
            Self::UnknownError => raw::SWIFTMMKV_UNKNOWN_ERROR,
            Self::StoreIsClosed => raw::SWIFTMMKV_STORE_IS_CLOSED,
            Self::Other(code) => code,
        }
    }

    /// Returns the static English description provided by `swiftmmkv_status_message`.
    pub fn message(self) -> &'static str {
        status_message(self.as_raw())
    }
}

pub(crate) fn status_message(code: raw::swiftmmkv_status) -> &'static str {
    // SAFETY: `swiftmmkv_status_message` returns a static, non-null NUL-terminated UTF-8 string.
    let ptr = unsafe { raw::swiftmmkv_status_message(code) };
    if ptr.is_null() {
        return "unknown swiftmmkv status";
    }
    unsafe { CStr::from_ptr(ptr) }
        .to_str()
        .unwrap_or("unknown swiftmmkv status")
}

/// An error returned by a SwiftMMKV operation.
#[derive(Debug, Clone, PartialEq, Eq)]
#[non_exhaustive]
pub enum Error {
    /// The store could not be opened.
    OpenFailed,
    /// The encryption key is empty or longer than its cipher allows.
    InvalidEncryptionKey,
    /// The store could not be re-encrypted.
    RekeyFailed,
    /// The store is open in this process, so its files cannot be removed or replaced.
    StoreIsOpen,
    /// Some stores in the directory are open in this process; `removed` others were deleted.
    StoresAreOpen {
        /// Number of closed stores removed before reporting open ones.
        removed: usize,
    },
    /// The directory exists but its contents cannot be listed.
    DirectoryUnreadable,
    /// The store is suspended and turned the operation away.
    StoreIsSuspended,
    /// An argument is invalid or unknown to this version of the interface.
    InvalidArgument,
    /// The store's files could not be copied into the backup directory.
    BackupFailed,
    /// The store could not be overwritten with its copy in the backup directory.
    RestoreFailed,
    /// Some stores could not be backed up; `backed_up` others succeeded.
    StoresNotBackedUp {
        /// Number of stores backed up successfully.
        backed_up: usize,
    },
    /// Some stores could not be restored; `restored` others succeeded.
    StoresNotRestored {
        /// Number of stores restored successfully.
        restored: usize,
    },
    /// The backup copy does not match its checksum.
    BackupInvalid,
    /// The backup directory is the same as the store directory.
    BackupIsStoreDirectory,
    /// The store did not accept a write.
    WriteFailed,
    /// The app group container is unavailable.
    AppGroupContainerUnavailable,
    /// The store's file could not be rewritten without expiries.
    DisableExpiryFailed,
    /// The operation failed in a way this version of the interface has no status for.
    UnknownError,
    /// The store is closed and turns every operation away.
    StoreIsClosed,
    /// A status code introduced by a newer version of the C library.
    OtherStatus {
        /// The raw C status code.
        code: i32,
        /// The message reported by `swiftmmkv_status_message`.
        message: &'static str,
    },
    /// `close()` or `suspend()` was called while this thread holds an exclusive lock on the store.
    Locked,
    /// Exclusive unlock returned `false`, indicating the lock was released from a different thread.
    LockThreadMismatch,
    /// A path or string contained an interior NUL byte or invalid UTF-8.
    InvalidString,
    /// The linked C library's ABI version does not match the header this crate was built against.
    AbiMismatch {
        /// ABI version expected by this crate.
        expected: u32,
        /// ABI version reported by the linked library.
        actual: u32,
    },
}

impl Error {
    /// Constructs an [`Error`] from a raw C status code, returning `Ok(())` for `SWIFTMMKV_OK`.
    pub(crate) fn from_status(code: raw::swiftmmkv_status) -> Result<()> {
        Self::from_status_with_count(code, 0)
    }

    /// Constructs an [`Error`] from a raw C status code and a partial-completion count.
    pub(crate) fn from_status_with_count(
        code: raw::swiftmmkv_status,
        completed: usize,
    ) -> Result<()> {
        let Some(status) = Status::from_raw(code) else {
            return Ok(());
        };
        Err(match status {
            Status::OpenFailed => Self::OpenFailed,
            Status::InvalidEncryptionKey => Self::InvalidEncryptionKey,
            Status::RekeyFailed => Self::RekeyFailed,
            Status::StoreIsOpen => Self::StoreIsOpen,
            Status::StoresAreOpen => Self::StoresAreOpen { removed: completed },
            Status::DirectoryUnreadable => Self::DirectoryUnreadable,
            Status::StoreIsSuspended => Self::StoreIsSuspended,
            Status::InvalidArgument => Self::InvalidArgument,
            Status::BackupFailed => Self::BackupFailed,
            Status::RestoreFailed => Self::RestoreFailed,
            Status::StoresNotBackedUp => Self::StoresNotBackedUp {
                backed_up: completed,
            },
            Status::StoresNotRestored => Self::StoresNotRestored {
                restored: completed,
            },
            Status::BackupInvalid => Self::BackupInvalid,
            Status::BackupIsStoreDirectory => Self::BackupIsStoreDirectory,
            Status::WriteFailed => Self::WriteFailed,
            Status::AppGroupContainerUnavailable => Self::AppGroupContainerUnavailable,
            Status::DisableExpiryFailed => Self::DisableExpiryFailed,
            Status::UnknownError => Self::UnknownError,
            Status::StoreIsClosed => Self::StoreIsClosed,
            Status::Other(raw_code) => Self::OtherStatus {
                code: raw_code,
                message: status_message(raw_code),
            },
        })
    }

    /// Returns the underlying [`Status`] if this error originated from the C interface.
    pub const fn status(&self) -> Option<Status> {
        match *self {
            Self::OpenFailed => Some(Status::OpenFailed),
            Self::InvalidEncryptionKey => Some(Status::InvalidEncryptionKey),
            Self::RekeyFailed => Some(Status::RekeyFailed),
            Self::StoreIsOpen => Some(Status::StoreIsOpen),
            Self::StoresAreOpen { .. } => Some(Status::StoresAreOpen),
            Self::DirectoryUnreadable => Some(Status::DirectoryUnreadable),
            Self::StoreIsSuspended => Some(Status::StoreIsSuspended),
            Self::InvalidArgument => Some(Status::InvalidArgument),
            Self::BackupFailed => Some(Status::BackupFailed),
            Self::RestoreFailed => Some(Status::RestoreFailed),
            Self::StoresNotBackedUp { .. } => Some(Status::StoresNotBackedUp),
            Self::StoresNotRestored { .. } => Some(Status::StoresNotRestored),
            Self::BackupInvalid => Some(Status::BackupInvalid),
            Self::BackupIsStoreDirectory => Some(Status::BackupIsStoreDirectory),
            Self::WriteFailed => Some(Status::WriteFailed),
            Self::AppGroupContainerUnavailable => Some(Status::AppGroupContainerUnavailable),
            Self::DisableExpiryFailed => Some(Status::DisableExpiryFailed),
            Self::UnknownError => Some(Status::UnknownError),
            Self::StoreIsClosed => Some(Status::StoreIsClosed),
            Self::OtherStatus { code, .. } => Some(Status::Other(code)),
            Self::Locked
            | Self::LockThreadMismatch
            | Self::InvalidString
            | Self::AbiMismatch { .. } => None,
        }
    }

    /// Returns the raw C `swiftmmkv_status` code if this error originated from the C interface.
    pub const fn status_code(&self) -> Option<raw::swiftmmkv_status> {
        match self.status() {
            Some(status) => Some(status.as_raw()),
            None => None,
        }
    }
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::OtherStatus { code, message } => {
                write!(f, "swiftmmkv error ({code}): {message}")
            }
            Self::StoresAreOpen { removed } => {
                write!(
                    f,
                    "{} ({removed} other store(s) removed)",
                    Status::StoresAreOpen.message()
                )
            }
            Self::StoresNotBackedUp { backed_up } => {
                write!(
                    f,
                    "{} ({backed_up} other store(s) backed up)",
                    Status::StoresNotBackedUp.message()
                )
            }
            Self::StoresNotRestored { restored } => {
                write!(
                    f,
                    "{} ({restored} other store(s) restored)",
                    Status::StoresNotRestored.message()
                )
            }
            Self::Locked => {
                write!(
                    f,
                    "cannot close or suspend a store while this thread holds its exclusive lock"
                )
            }
            Self::LockThreadMismatch => {
                write!(
                    f,
                    "exclusive lock was unlocked from a different OS thread than the one that acquired it"
                )
            }
            Self::InvalidString => {
                write!(
                    f,
                    "string or path contains an interior NUL byte or invalid UTF-8"
                )
            }
            Self::AbiMismatch { expected, actual } => {
                write!(
                    f,
                    "swiftmmkv ABI version mismatch: expected {expected}, linked library reported {actual}"
                )
            }
            other => {
                if let Some(status) = other.status() {
                    f.write_str(status.message())
                } else {
                    write!(f, "{other:?}")
                }
            }
        }
    }
}

impl std::error::Error for Error {}
