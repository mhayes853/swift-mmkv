//! Idiomatic Rust bindings for `swift-mmkv`, a wrapper around Tencent's MMKV memory-mapped
//! key-value store.
//!
//! Stores written through this crate are wire-compatible with Swift's `SwiftMMKV`, Go, Python,
//! and `react-native-mmkv`.
//!
//! # Quick start
//!
//! ```no_run
//! use swiftmmkv::{Config, Mode, Store};
//!
//! let config = Config::new("/var/lib/app/mmkv", Mode::SingleProcess);
//! let store = Store::open(&config)?;
//!
//! store.set("username", "blob");
//! store.set("volume", 0.8_f64);
//!
//! let username: Option<String> = store.get("username");
//! let volume = store.get::<f64>("volume").unwrap_or(1.0);
//! store.close()?;
//! # Ok::<(), swiftmmkv::Error>(())
//! ```

#![warn(missing_docs)]

mod changes;
mod config;
mod converter;
mod directory;
mod error;
mod expiry;
mod ffi_util;
mod key;
pub mod logging;
mod store;
mod value;

use std::ffi::{c_char, c_void};

use swiftmmkv_sys as raw;

pub use crate::changes::{ChangeBatch, Changes, Subscription, Values};
pub use crate::config::{Config, Encryption, FileProtection, Mode, Recovery};
pub use crate::converter::{BytesConverter, Converter, TextConverter};
pub use crate::directory::Directory;
pub use crate::error::{Error, Result, Status};
pub use crate::expiry::Expiry;
pub use crate::key::{
    AsKeyName, ConvertedKey, DefaultConvertedKey, DefaultKey, IntoKeyWrite, Key, ObservableKey,
    ReadableKey, UpdatableKey, WritableKey,
};
pub use crate::store::{ExclusiveGuard, Store};
pub use crate::value::{
    Number, ReadValue, SafeNumber, Value, ValueReader, ValueWriter, WriteValue,
};

use crate::changes::release_context;
use crate::ffi_util::{assert_abi_version, catch_callback_panic, cstr_to_cow};

/// The check a store's file failed as it was loaded.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
#[non_exhaustive]
pub enum IntegrityFailureKind {
    /// The file's contents did not match its checksum.
    Checksum,
    /// The file was shorter or longer than its recorded length.
    FileLength,
    /// A failure kind introduced by a newer version of the C library.
    Other(i32),
}

impl IntegrityFailureKind {
    const fn from_raw(kind: raw::swiftmmkv_integrity_failure_kind) -> Self {
        match kind {
            raw::SWIFTMMKV_INTEGRITY_FAILURE_CHECKSUM => Self::Checksum,
            raw::SWIFTMMKV_INTEGRITY_FAILURE_FILE_LENGTH => Self::FileLength,
            other => Self::Other(other),
        }
    }
}

/// Information about a store whose file failed its integrity check on load.
///
/// MMKV reports the store identifier alone, so stores with the same identifier in different
/// directories cannot be distinguished here.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct IntegrityFailure {
    /// The identifier of the store that failed its integrity check.
    pub id: String,
    /// Which integrity check failed.
    pub kind: IntegrityFailureKind,
}

type IntegrityHandlerBox = Box<dyn Fn(IntegrityFailure) + Send + Sync>;

extern "C" fn integrity_trampoline(
    context: *mut c_void,
    id: *const c_char,
    kind: raw::swiftmmkv_integrity_failure_kind,
) {
    catch_callback_panic(|| {
        if context.is_null() {
            return;
        }
        // SAFETY: `context` stays alive until `release_context::<IntegrityHandlerBox>` runs.
        let handler = unsafe { &*(context as *const IntegrityHandlerBox) };
        let id = unsafe { cstr_to_cow(id) }.into_owned();
        handler(IntegrityFailure {
            id,
            kind: IntegrityFailureKind::from_raw(kind),
        });
    });
}

/// Subscribes to file integrity failures across all stores in this process.
///
/// Subscribe before opening stores to be notified when any store's file fails its checksum or
/// length check on load. The callback runs while MMKV holds the store's lock, so it **must not**
/// read or write a store.
///
/// Dropping the returned [`Subscription`] cancels it; call [`Subscription::detach`] to keep it
/// active for the lifetime of the process.
pub fn subscribe_to_integrity_failures(
    on_failure: impl Fn(IntegrityFailure) + Send + Sync + 'static,
) -> Subscription {
    assert_abi_version();
    let boxed: Box<IntegrityHandlerBox> = Box::new(Box::new(on_failure));
    let ctx = Box::into_raw(boxed).cast::<c_void>();
    // SAFETY: `ctx` is owned by the C registration until `release_context` runs.
    let sub_ptr = unsafe {
        raw::swiftmmkv_subscribe_to_integrity_failures(
            ctx,
            integrity_trampoline,
            Some(release_context::<IntegrityHandlerBox>),
        )
    };
    Subscription::new(sub_ptr, None)
}
