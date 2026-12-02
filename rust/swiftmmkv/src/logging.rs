//! Process-wide MMKV logging configuration.
//!
//! Logging is shared by every store in the process. By default, warnings and errors are printed
//! to standard error (or logcat on Android).

use std::ffi::{c_char, c_void};
use std::ptr;

use swiftmmkv_sys as raw;

use crate::changes::release_context;
use crate::ffi_util::{assert_abi_version, catch_callback_panic, cstr_to_cow};

/// Severity level for MMKV log messages.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum LogLevel {
    /// Informational messages (file loads, growth, etc.).
    Info,
    /// Unexpected situations MMKV recovered from.
    Warning,
    /// Failures such as unreadable or corrupt files.
    Error,
    /// Disables logging when set as the minimum level; no message has this level.
    None,
}

impl LogLevel {
    pub(crate) const fn to_raw(self) -> raw::swiftmmkv_log_level {
        match self {
            Self::Info => raw::SWIFTMMKV_LOG_INFO,
            Self::Warning => raw::SWIFTMMKV_LOG_WARNING,
            Self::Error => raw::SWIFTMMKV_LOG_ERROR,
            Self::None => raw::SWIFTMMKV_LOG_NONE,
        }
    }

    pub(crate) const fn from_raw(level: raw::swiftmmkv_log_level) -> Self {
        match level {
            raw::SWIFTMMKV_LOG_INFO => Self::Info,
            raw::SWIFTMMKV_LOG_WARNING => Self::Warning,
            raw::SWIFTMMKV_LOG_ERROR => Self::Error,
            _ => Self::None,
        }
    }
}

/// A log message emitted by MMKV, borrowed for the duration of the log handler callback.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct LogMessage<'a> {
    /// Severity level of the message.
    pub level: LogLevel,
    /// Message text.
    pub text: &'a str,
    /// MMKV source file that emitted the message.
    pub file: &'a str,
    /// MMKV function that emitted the message.
    pub function: &'a str,
    /// Source line number.
    pub line: i32,
}

/// Returns the least severe log level currently emitted (defaults to [`LogLevel::Warning`]).
pub fn minimum_level() -> LogLevel {
    assert_abi_version();
    // SAFETY: Pure query with no preconditions.
    LogLevel::from_raw(unsafe { raw::swiftmmkv_log_minimum_level() })
}

/// Sets the least severe log level emitted by MMKV.
pub fn set_minimum_level(level: LogLevel) {
    assert_abi_version();
    unsafe { raw::swiftmmkv_log_set_minimum_level(level.to_raw()) };
}

type LogHandlerBox = Box<dyn Fn(LogMessage<'_>) + Send + Sync>;

extern "C" fn log_trampoline(
    context: *mut c_void,
    level: raw::swiftmmkv_log_level,
    text: *const c_char,
    file: *const c_char,
    function: *const c_char,
    line: i32,
) {
    catch_callback_panic(|| {
        if context.is_null() {
            return;
        }
        // SAFETY: `context` stays alive until `release_context::<LogHandlerBox>` runs.
        let handler = unsafe { &*(context as *const LogHandlerBox) };
        let text = unsafe { cstr_to_cow(text) };
        let file = unsafe { cstr_to_cow(file) };
        let function = unsafe { cstr_to_cow(function) };
        handler(LogMessage {
            level: LogLevel::from_raw(level),
            text: &text,
            file: &file,
            function: &function,
            line,
        });
    });
}

/// Routes all MMKV log messages to `handler`.
///
/// The handler runs synchronously on the thread that logged the message, usually while MMKV holds
/// the store's lock, so it **must not** read or write any [`Store`](crate::Store).
///
/// Replaces any previously installed handler and releases its context.
pub fn set_handler(handler: impl Fn(LogMessage<'_>) + Send + Sync + 'static) {
    assert_abi_version();
    let boxed: Box<LogHandlerBox> = Box::new(Box::new(handler));
    let ctx = Box::into_raw(boxed).cast::<c_void>();
    unsafe {
        raw::swiftmmkv_log_set_handler(
            ctx,
            Some(log_trampoline),
            Some(release_context::<LogHandlerBox>),
        );
    }
}

/// Restores MMKV's default logging destination (stderr, or logcat on Android).
pub fn reset_handler() {
    assert_abi_version();
    unsafe { raw::swiftmmkv_log_set_handler(ptr::null_mut(), None, None) };
}

/// Bridges all MMKV log messages into the `log` crate under the `"swiftmmkv"` target.
///
/// Requires the optional `log` Cargo feature.
#[cfg(feature = "log")]
pub fn bridge_to_log() {
    set_handler(|msg| {
        let level = match msg.level {
            LogLevel::Info => log::Level::Info,
            LogLevel::Warning => log::Level::Warn,
            LogLevel::Error => log::Level::Error,
            LogLevel::None => return,
        };
        log::log!(
            target: "swiftmmkv",
            level,
            "{} ({}:{} in {})",
            msg.text,
            msg.file,
            msg.line,
            msg.function,
        );
    });
}
