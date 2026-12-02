use std::fmt;
use std::path::{Path, PathBuf};
use std::ptr;

use swiftmmkv_sys as raw;

use crate::error::Result;
use crate::expiry::Expiry;
use crate::ffi_util::{assert_abi_version, path_to_cstring, read_string_buffer, to_cstring};

/// Whether anything other than this copy of MMKV may have a store's files open.
///
/// Every opener of a store's files must agree on the mode; choosing the wrong mode loses writes.
/// Because of this, `Mode` intentionally has no `Default`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Mode {
    /// Nothing else has the store's files open, so reads and writes take no file lock.
    SingleProcess,
    /// Another process or another copy of MMKV in this process may have the files open.
    MultiProcess,
}

impl Mode {
    pub(crate) const fn to_raw(self) -> raw::swiftmmkv_mode {
        match self {
            Self::SingleProcess => raw::SWIFTMMKV_MODE_SINGLE_PROCESS,
            Self::MultiProcess => raw::SWIFTMMKV_MODE_MULTI_PROCESS,
        }
    }
}

/// The cipher and key used to encrypt a store's contents.
#[derive(Clone, PartialEq, Eq)]
pub enum Encryption {
    /// Unencrypted store.
    None,
    /// AES-128 in CFB mode, with a key of 1 to 16 bytes.
    Aes128(Vec<u8>),
    /// AES-256 in CFB mode, with a key of 1 to 32 bytes.
    Aes256(Vec<u8>),
}

impl Encryption {
    /// Constructs an AES-128 encryption setting from any byte slice or UTF-8 string.
    pub fn aes128(key: impl AsRef<[u8]>) -> Self {
        Self::Aes128(key.as_ref().to_vec())
    }

    /// Constructs an AES-256 encryption setting from any byte slice or UTF-8 string.
    pub fn aes256(key: impl AsRef<[u8]>) -> Self {
        Self::Aes256(key.as_ref().to_vec())
    }

    pub(crate) fn to_raw_parts(
        &self,
    ) -> (raw::swiftmmkv_encryption, *const std::ffi::c_void, usize) {
        match self {
            Self::None => (raw::SWIFTMMKV_ENCRYPTION_NONE, ptr::null(), 0),
            Self::Aes128(key) => {
                let ptr = if key.is_empty() {
                    ptr::null()
                } else {
                    key.as_ptr().cast()
                };
                (raw::SWIFTMMKV_ENCRYPTION_AES128, ptr, key.len())
            }
            Self::Aes256(key) => {
                let ptr = if key.is_empty() {
                    ptr::null()
                } else {
                    key.as_ptr().cast()
                };
                (raw::SWIFTMMKV_ENCRYPTION_AES256, ptr, key.len())
            }
        }
    }
}

impl fmt::Debug for Encryption {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::None => f.write_str("Encryption::None"),
            Self::Aes128(k) => write!(f, "Encryption::Aes128(<{} bytes redacted>)", k.len()),
            Self::Aes256(k) => write!(f, "Encryption::Aes256(<{} bytes redacted>)", k.len()),
        }
    }
}

/// What to do when a store's file fails its integrity check while loading.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default)]
pub enum Recovery {
    /// Discard the file's contents and start empty.
    #[default]
    Discard,
    /// Keep whatever key-value pairs can still be read.
    Recover,
}

impl Recovery {
    pub(crate) const fn to_raw(self) -> raw::swiftmmkv_recovery {
        match self {
            Self::Discard => raw::SWIFTMMKV_RECOVERY_DISCARD,
            Self::Recover => raw::SWIFTMMKV_RECOVERY_RECOVER,
        }
    }
}

/// The data protection class applied to a store's files on Apple platforms.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default)]
pub enum FileProtection {
    /// Readable once the device has been unlocked for the first time after boot.
    #[default]
    CompleteUntilFirstUserAuthentication,
    /// Always readable, even before first unlock.
    None,
    /// Leave the files' existing protection class unchanged.
    Unchanged,
}

impl FileProtection {
    pub(crate) const fn to_raw(self) -> raw::swiftmmkv_file_protection {
        match self {
            Self::CompleteUntilFirstUserAuthentication => {
                raw::SWIFTMMKV_FILE_PROTECTION_COMPLETE_UNTIL_FIRST_USER_AUTHENTICATION
            }
            Self::None => raw::SWIFTMMKV_FILE_PROTECTION_NONE,
            Self::Unchanged => raw::SWIFTMMKV_FILE_PROTECTION_UNCHANGED,
        }
    }
}

/// Configuration for opening a [`Store`](crate::Store).
///
/// Pass a `&Config` to [`Store::open`](crate::Store::open). Configuration is never global.
#[derive(Debug, Clone, PartialEq)]
pub struct Config {
    directory: PathBuf,
    mode: Mode,
    id: String,
    read_only: bool,
    encryption: Encryption,
    expected_capacity: usize,
    recovery: Recovery,
    file_protection: FileProtection,
    compare_before_set: bool,
    item_size_limit: usize,
    default_expiry: Option<Expiry>,
}

impl Config {
    /// The default store identifier (`"mmkv.default"`).
    pub const DEFAULT_ID: &'static str = "mmkv.default";

    /// Creates a configuration for `"mmkv.default"` in `directory` with the given [`Mode`].
    pub fn new(directory: impl Into<PathBuf>, mode: Mode) -> Self {
        Self {
            directory: directory.into(),
            mode,
            id: Self::DEFAULT_ID.to_string(),
            read_only: false,
            encryption: Encryption::None,
            expected_capacity: 0,
            recovery: Recovery::Discard,
            file_protection: FileProtection::CompleteUntilFirstUserAuthentication,
            compare_before_set: false,
            item_size_limit: 0,
            default_expiry: None,
        }
    }

    /// Creates a configuration for a single-process store in a fresh temporary directory.
    ///
    /// Useful for tests and short-lived stores. Customize any option before passing to
    /// [`Store::open`](crate::Store::open).
    pub fn temporary() -> Self {
        assert_abi_version();
        // SAFETY: `swiftmmkv_configuration_create_temporary` returns a newly allocated config.
        let raw_cfg = unsafe { raw::swiftmmkv_configuration_create_temporary() };
        assert!(
            !raw_cfg.is_null(),
            "swiftmmkv_configuration_create_temporary returned NULL"
        );
        let dir = read_string_buffer(|buf, cap, out_len| {
            // SAFETY: `raw_cfg` is valid and `out_len` is non-null.
            unsafe { raw::swiftmmkv_configuration_directory(raw_cfg, buf, cap, out_len) };
            true
        })
        .unwrap_or_default();
        // SAFETY: `raw_cfg` is uniquely owned here.
        unsafe { raw::swiftmmkv_configuration_destroy(raw_cfg) };
        Self::new(dir, Mode::SingleProcess)
    }

    /// Returns the store's directory path.
    pub fn directory(&self) -> &Path {
        &self.directory
    }

    /// Returns the store's identifier.
    pub fn id_str(&self) -> &str {
        &self.id
    }

    /// Returns the configured [`Mode`].
    pub const fn get_mode(&self) -> Mode {
        self.mode
    }

    /// Sets the store's identifier, which names its files inside the directory.
    pub fn id(mut self, id: impl Into<String>) -> Self {
        self.id = id.into();
        self
    }

    /// Changes the store's directory path.
    pub fn with_directory(mut self, directory: impl Into<PathBuf>) -> Self {
        self.directory = directory.into();
        self
    }

    /// Changes the store's [`Mode`].
    pub fn mode(mut self, mode: Mode) -> Self {
        self.mode = mode;
        self
    }

    /// Sets whether writes are rejected.
    pub fn read_only(mut self, read_only: bool) -> Self {
        self.read_only = read_only;
        self
    }

    /// Sets the encryption cipher and key.
    pub fn encryption(mut self, encryption: Encryption) -> Self {
        self.encryption = encryption;
        self
    }

    /// Sets the initial file size in bytes. Zero uses one memory page.
    pub fn expected_capacity(mut self, bytes: usize) -> Self {
        self.expected_capacity = bytes;
        self
    }

    /// Sets what to do if the store's file fails its integrity check on load.
    pub fn recovery(mut self, recovery: Recovery) -> Self {
        self.recovery = recovery;
        self
    }

    /// Sets the Apple file data protection class applied on open.
    pub fn file_protection(mut self, protection: FileProtection) -> Self {
        self.file_protection = protection;
        self
    }

    /// Sets whether identical writes are skipped to avoid growing the file.
    pub fn compare_before_set(mut self, enabled: bool) -> Self {
        self.compare_before_set = enabled;
        self
    }

    /// Sets the maximum key-value pair size in bytes. Zero means no limit.
    pub fn item_size_limit(mut self, bytes: usize) -> Self {
        self.item_size_limit = bytes;
        self
    }

    /// Sets the default [`Expiry`] used when writes specify [`Expiry::DEFAULT`].
    ///
    /// Passing [`Expiry::DEFAULT`] fails when opening the store with
    /// [`Error::InvalidArgument`](crate::Error::InvalidArgument).
    pub fn default_expiry(mut self, expiry: Expiry) -> Self {
        self.default_expiry = Some(expiry);
        self
    }

    /// Materializes a temporary C `swiftmmkv_configuration` wrapped in an RAII guard.
    pub(crate) fn to_raw(&self) -> Result<RawConfigGuard> {
        let dir_c = path_to_cstring(&self.directory)?;
        let id_c = to_cstring(&self.id).ok_or(crate::Error::InvalidString)?;

        // SAFETY: `dir_c` is a valid NUL-terminated UTF-8 C string.
        let ptr =
            unsafe { raw::swiftmmkv_configuration_create(dir_c.as_ptr(), self.mode.to_raw()) };
        let guard = RawConfigGuard(ptr);

        unsafe {
            raw::swiftmmkv_configuration_set_id(guard.0, id_c.as_ptr());
            raw::swiftmmkv_configuration_set_read_only(guard.0, self.read_only);
            let (enc_kind, key_ptr, key_len) = self.encryption.to_raw_parts();
            raw::swiftmmkv_configuration_set_encryption(guard.0, enc_kind, key_ptr, key_len);
            raw::swiftmmkv_configuration_set_expected_capacity(guard.0, self.expected_capacity);
            raw::swiftmmkv_configuration_set_recovery(guard.0, self.recovery.to_raw());
            raw::swiftmmkv_configuration_set_file_protection(
                guard.0,
                self.file_protection.to_raw(),
            );
            raw::swiftmmkv_configuration_set_compare_before_set(guard.0, self.compare_before_set);
            raw::swiftmmkv_configuration_set_item_size_limit(guard.0, self.item_size_limit);
            if let Some(exp) = self.default_expiry {
                raw::swiftmmkv_configuration_set_default_expiry(guard.0, exp.to_raw());
            }
        }

        Ok(guard)
    }
}

pub(crate) struct RawConfigGuard(pub(crate) *mut raw::swiftmmkv_configuration);

impl Drop for RawConfigGuard {
    fn drop(&mut self) {
        // SAFETY: `self.0` was created by `swiftmmkv_configuration_create` and is owned here.
        unsafe { raw::swiftmmkv_configuration_destroy(self.0) };
    }
}
