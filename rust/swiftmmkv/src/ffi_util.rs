use std::ffi::{c_char, c_void, CStr, CString};
use std::panic::{self, AssertUnwindSafe};
use std::path::Path;
use std::ptr;
use std::sync::OnceLock;

use swiftmmkv_sys as raw;

use crate::error::{Error, Result};

static ABI_CHECKED: OnceLock<std::result::Result<(), (u32, u32)>> = OnceLock::new();

/// Verifies once per process that the linked `libswiftmmkv` ABI version matches the
/// header `swiftmmkv-sys` was compiled against.
pub(crate) fn check_abi_version() -> Result<()> {
    let result = ABI_CHECKED.get_or_init(|| {
        // SAFETY: `swiftmmkv_abi_version` takes no arguments and is always safe to call.
        let actual = unsafe { raw::swiftmmkv_abi_version() };
        if actual == raw::SWIFTMMKV_ABI_VERSION {
            Ok(())
        } else {
            Err((raw::SWIFTMMKV_ABI_VERSION, actual))
        }
    });
    match *result {
        Ok(()) => Ok(()),
        Err((expected, actual)) => Err(Error::AbiMismatch { expected, actual }),
    }
}

/// Same as [`check_abi_version`], panicking on mismatch for infallible entry points.
pub(crate) fn assert_abi_version() {
    if let Err(err) = check_abi_version() {
        panic!("{err}");
    }
}

/// Converts a Rust `&str` to a NUL-terminated [`CString`], returning `None` if it contains `\0`.
pub(crate) fn to_cstring(s: &str) -> Option<CString> {
    CString::new(s).ok()
}

/// Converts a `(prefix, Option<separator>)` pair into C strings, returning `None` if either
/// contains an interior NUL byte.
pub(crate) fn prefix_and_separator(
    prefix: &str,
    separator: Option<&str>,
) -> Option<(CString, Option<CString>)> {
    let c_prefix = to_cstring(prefix)?;
    let c_sep = match separator {
        Some(sep) => Some(to_cstring(sep)?),
        None => None,
    };
    Some((c_prefix, c_sep))
}

/// Converts a [`Path`] to a NUL-terminated UTF-8 [`CString`].
pub(crate) fn path_to_cstring(path: &Path) -> Result<CString> {
    let s = path.to_str().ok_or(Error::InvalidString)?;
    CString::new(s).map_err(|_| Error::InvalidString)
}

/// Returns `NULL` for an empty byte slice, or its data pointer otherwise.
#[inline]
pub(crate) fn bytes_ptr<T>(bytes: &[u8]) -> *const T {
    if bytes.is_empty() {
        ptr::null()
    } else {
        bytes.as_ptr().cast()
    }
}

/// Packs an iterator of strings into MMKV's NUL-terminated packed list format.
/// Returns `None` if any string contains an interior NUL byte.
pub(crate) fn pack_strings<S: AsRef<str>>(iter: impl IntoIterator<Item = S>) -> Option<Vec<u8>> {
    let mut out = Vec::new();
    for item in iter {
        let bytes = item.as_ref().as_bytes();
        if bytes.contains(&0) {
            return None;
        }
        out.extend_from_slice(bytes);
        out.push(0);
    }
    Some(out)
}

/// Unpacks a NUL-terminated packed string list into `Vec<String>`.
pub(crate) fn unpack_strings(buf: &[u8], count: usize) -> Vec<String> {
    if count == 0 {
        return Vec::new();
    }
    buf.split(|&b| b == 0)
        .take(count)
        .map(|slice| String::from_utf8_lossy(slice).into_owned())
        .collect()
}

/// Reads a NUL-terminated string using the `swiftmmkv.h` "Buffers" convention, retrying when the
/// buffer is too small and checking the reported length on every attempt.
pub(crate) fn read_string_buffer<F>(mut call: F) -> Option<String>
where
    F: FnMut(*mut c_char, usize, *mut usize) -> bool,
{
    let mut buf = vec![0u8; 256];
    loop {
        let mut out_len: usize = 0;
        if !call(buf.as_mut_ptr().cast(), buf.len(), &mut out_len) {
            return None;
        }
        // Per swiftmmkv.h: `out_length` excludes the NUL terminator, so the string was copied
        // if and only if `out_length < capacity`.
        if out_len < buf.len() {
            return Some(String::from_utf8_lossy(&buf[..out_len]).into_owned());
        }
        buf.resize(out_len.saturating_add(1), 0);
    }
}

/// Reads a byte buffer using the `swiftmmkv.h` "Buffers" convention into a caller-provided `Vec`,
/// resizing as needed and retrying if a concurrent writer grew the value.
pub(crate) fn read_bytes_into_buffer<F>(dst: &mut Vec<u8>, mut call: F) -> Option<usize>
where
    F: FnMut(*mut c_void, usize, *mut usize) -> bool,
{
    if dst.capacity() == 0 {
        dst.reserve(256);
    }
    dst.resize(dst.capacity(), 0);
    loop {
        let mut out_count: usize = 0;
        if !call(dst.as_mut_ptr().cast(), dst.len(), &mut out_count) {
            dst.clear();
            return None;
        }
        // Per swiftmmkv.h: bytes were copied if and only if `out_count <= capacity`.
        if out_count <= dst.len() {
            dst.truncate(out_count);
            return Some(out_count);
        }
        dst.resize(out_count, 0);
    }
}

/// Reads a packed string list using the `swiftmmkv.h` "Buffers" convention, retrying if a
/// concurrent writer grew the list.
pub(crate) fn read_packed_strings_buffer<F>(mut call: F) -> Option<Vec<String>>
where
    F: FnMut(*mut c_char, usize, *mut usize, *mut usize) -> bool,
{
    let mut buf = vec![0u8; 512];
    loop {
        let mut out_size: usize = 0;
        let mut out_count: usize = 0;
        if !call(
            buf.as_mut_ptr().cast(),
            buf.len(),
            &mut out_size,
            &mut out_count,
        ) {
            return None;
        }
        // Per swiftmmkv.h: list was copied if and only if `out_size <= capacity`.
        if out_size <= buf.len() {
            return Some(unpack_strings(&buf[..out_size], out_count));
        }
        buf.resize(out_size, 0);
    }
}

/// Safely converts a non-null C string pointer to a borrowed `&str` (UTF-8 lossy fallback).
///
/// # Safety
/// `ptr` must be valid for reads up to its NUL terminator for the lifetime `'a`.
pub(crate) unsafe fn cstr_to_cow<'a>(ptr: *const c_char) -> std::borrow::Cow<'a, str> {
    if ptr.is_null() {
        std::borrow::Cow::Borrowed("")
    } else {
        unsafe { CStr::from_ptr(ptr) }.to_string_lossy()
    }
}

/// Runs a callback body inside `catch_unwind` so panics never unwind across an `extern "C"` boundary.
pub(crate) fn catch_callback_panic<F: FnOnce()>(f: F) {
    if let Err(payload) = panic::catch_unwind(AssertUnwindSafe(f)) {
        let msg = if let Some(s) = payload.downcast_ref::<&str>() {
            *s
        } else if let Some(s) = payload.downcast_ref::<String>() {
            s.as_str()
        } else {
            "non-string panic payload"
        };
        #[cfg(feature = "log")]
        log::error!(target: "swiftmmkv", "panic caught inside callback: {msg}");
        #[cfg(not(feature = "log"))]
        eprintln!("swiftmmkv: panic caught inside callback: {msg}");
    }
}
