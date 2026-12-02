use std::time::{Duration, SystemTime, UNIX_EPOCH};

use swiftmmkv_sys as raw;

use crate::ffi_util::assert_abi_version;

#[derive(Debug, Clone, Copy, PartialEq)]
enum ExpiryRepr {
    Default,
    Never,
    AfterSeconds(f64),
    AtUnixSeconds(f64),
}

/// How long a store keeps a written value.
///
/// `Expiry` is an opaque plain value: it can be copied, stored, and shared across threads.
///
/// An expired key reads as if it had been removed and is omitted from keys and counts.
/// MMKV rounds durations up to whole seconds with a minimum of one second, using the
/// device's wall clock. Passing a non-number (`f64::NAN`) produces an expiry that writes
/// reject.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Expiry(ExpiryRepr);

impl Expiry {
    /// Use the store's configured default expiry (`SWIFTMMKV_EXPIRY_DEFAULT`).
    pub const DEFAULT: Self = Self(ExpiryRepr::Default);

    /// Keep the value until it is explicitly removed.
    pub const NEVER: Self = Self(ExpiryRepr::Never);

    /// Keep the value for `duration` from the moment it is written.
    pub const fn after(duration: Duration) -> Self {
        Self(ExpiryRepr::AfterSeconds(duration.as_secs_f64()))
    }

    /// Keep the value for `seconds` from the moment it is written.
    ///
    /// A `NaN` value creates an expiry that every write rejects.
    pub const fn after_seconds(seconds: f64) -> Self {
        Self(ExpiryRepr::AfterSeconds(seconds))
    }

    /// Keep the value until `time` according to the system clock.
    ///
    /// A timestamp in the past is kept for one second; a timestamp beyond MMKV's 32-bit
    /// epoch limit (year 2106) means never.
    pub fn at(time: SystemTime) -> Self {
        let secs = match time.duration_since(UNIX_EPOCH) {
            Ok(d) => d.as_secs_f64(),
            Err(err) => -err.duration().as_secs_f64(),
        };
        Self(ExpiryRepr::AtUnixSeconds(secs))
    }

    /// Keep the value until `seconds_since_1970` seconds after the Unix epoch (UTC),
    /// matching JWT `exp` claims.
    pub const fn at_unix_seconds(seconds_since_1970: f64) -> Self {
        Self(ExpiryRepr::AtUnixSeconds(seconds_since_1970))
    }

    /// Converts this expiry to the C library's opaque `swiftmmkv_expiry` bit representation.
    pub(crate) fn to_raw(self) -> raw::swiftmmkv_expiry {
        assert_abi_version();
        match self.0 {
            ExpiryRepr::Default => raw::SWIFTMMKV_EXPIRY_DEFAULT,
            // SAFETY: These pure C functions take plain values and have no preconditions.
            ExpiryRepr::Never => unsafe { raw::swiftmmkv_expiry_never() },
            ExpiryRepr::AfterSeconds(s) => unsafe { raw::swiftmmkv_expiry_after(s) },
            ExpiryRepr::AtUnixSeconds(s) => unsafe { raw::swiftmmkv_expiry_at(s) },
        }
    }
}

impl Default for Expiry {
    fn default() -> Self {
        Self::DEFAULT
    }
}
