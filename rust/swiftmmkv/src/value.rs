use std::ffi::CString;
use std::ptr;

use swiftmmkv_sys as raw;

use crate::expiry::Expiry;
use crate::ffi_util::{
    pack_strings, read_bytes_into_buffer, read_packed_strings_buffer, read_string_buffer,
};

const MAX_SAFE_INT_I64: i64 = 1_i64 << 53;
const MAX_SAFE_INT_U64: u64 = 1_u64 << 53;
const MAX_SAFE_INT_F64: f64 = 9_007_199_254_740_992.0; // 2^53

/// Reads primitive MMKV representations for a single key.
///
/// Passed to [`ReadValue::read`] and [`Converter::read`](crate::Converter::read).
pub struct ValueReader<'a> {
    store: *mut raw::swiftmmkv_store,
    key: &'a CString,
}

impl<'a> ValueReader<'a> {
    pub(crate) fn new(store: *mut raw::swiftmmkv_store, key: &'a CString) -> Self {
        Self { store, key }
    }

    /// Reads a `bool`.
    pub fn bool(&self) -> Option<bool> {
        let mut out = false;
        // SAFETY: `self.store` and `self.key` are valid for the lifetime of this reader.
        unsafe { raw::swiftmmkv_store_get_bool(self.store, self.key.as_ptr(), &mut out) }
            .then_some(out)
    }

    /// Reads an `i32`.
    pub fn i32(&self) -> Option<i32> {
        let mut out = 0i32;
        unsafe { raw::swiftmmkv_store_get_int32(self.store, self.key.as_ptr(), &mut out) }
            .then_some(out)
    }

    /// Reads a `u32`.
    pub fn u32(&self) -> Option<u32> {
        let mut out = 0u32;
        unsafe { raw::swiftmmkv_store_get_uint32(self.store, self.key.as_ptr(), &mut out) }
            .then_some(out)
    }

    /// Reads an `i64`.
    pub fn i64(&self) -> Option<i64> {
        let mut out = 0i64;
        unsafe { raw::swiftmmkv_store_get_int64(self.store, self.key.as_ptr(), &mut out) }
            .then_some(out)
    }

    /// Reads a `u64`.
    pub fn u64(&self) -> Option<u64> {
        let mut out = 0u64;
        unsafe { raw::swiftmmkv_store_get_uint64(self.store, self.key.as_ptr(), &mut out) }
            .then_some(out)
    }

    /// Reads an `f32`.
    pub fn f32(&self) -> Option<f32> {
        let mut out = 0f32;
        unsafe { raw::swiftmmkv_store_get_float(self.store, self.key.as_ptr(), &mut out) }
            .then_some(out)
    }

    /// Reads an `f64`.
    pub fn f64(&self) -> Option<f64> {
        let mut out = 0f64;
        unsafe { raw::swiftmmkv_store_get_double(self.store, self.key.as_ptr(), &mut out) }
            .then_some(out)
    }

    /// Reads a UTF-8 `String`.
    pub fn string(&self) -> Option<String> {
        read_string_buffer(|buf, cap, out_len| unsafe {
            raw::swiftmmkv_store_get_string(self.store, self.key.as_ptr(), buf, cap, out_len)
        })
    }

    /// Reads raw bytes into a newly allocated `Vec<u8>`.
    pub fn bytes(&self) -> Option<Vec<u8>> {
        let mut buf = Vec::new();
        self.bytes_into(&mut buf)?;
        Some(buf)
    }

    /// Reads raw bytes into `dst`, reusing its allocation, and returns the byte count.
    pub fn bytes_into(&self, dst: &mut Vec<u8>) -> Option<usize> {
        read_bytes_into_buffer(dst, |buf, cap, out_count| unsafe {
            raw::swiftmmkv_store_get_bytes(self.store, self.key.as_ptr(), buf, cap, out_count)
        })
    }

    /// Reads a list of strings.
    pub fn strings(&self) -> Option<Vec<String>> {
        read_packed_strings_buffer(|buf, cap, out_size, out_count| unsafe {
            raw::swiftmmkv_store_get_strings(
                self.store,
                self.key.as_ptr(),
                buf,
                cap,
                out_size,
                out_count,
            )
        })
    }

    /// Reads an integer that was stored as a JavaScript-compatible `f64` number.
    ///
    /// Returns `None` if the key is missing, not a finite whole number, or out of range for `T`.
    pub fn number<T: SafeNumber>(&self) -> Option<T> {
        let v = self.f64()?;
        T::from_f64_exact(v)
    }
}

/// Writes primitive MMKV representations for a single key with a fixed expiry.
///
/// Passed to [`WriteValue::write`] and [`Converter::write`](crate::Converter::write).
pub struct ValueWriter<'a> {
    store: *mut raw::swiftmmkv_store,
    key: &'a CString,
    expiry: raw::swiftmmkv_expiry,
}

impl<'a> ValueWriter<'a> {
    pub(crate) fn new(store: *mut raw::swiftmmkv_store, key: &'a CString, expiry: Expiry) -> Self {
        Self {
            store,
            key,
            expiry: expiry.to_raw(),
        }
    }

    /// Writes a `bool`.
    pub fn set_bool(&mut self, value: bool) -> bool {
        unsafe { raw::swiftmmkv_store_set_bool(self.store, self.key.as_ptr(), value, self.expiry) }
    }

    /// Writes an `i32`.
    pub fn set_i32(&mut self, value: i32) -> bool {
        unsafe { raw::swiftmmkv_store_set_int32(self.store, self.key.as_ptr(), value, self.expiry) }
    }

    /// Writes a `u32`.
    pub fn set_u32(&mut self, value: u32) -> bool {
        unsafe {
            raw::swiftmmkv_store_set_uint32(self.store, self.key.as_ptr(), value, self.expiry)
        }
    }

    /// Writes an `i64`.
    pub fn set_i64(&mut self, value: i64) -> bool {
        unsafe { raw::swiftmmkv_store_set_int64(self.store, self.key.as_ptr(), value, self.expiry) }
    }

    /// Writes a `u64`.
    pub fn set_u64(&mut self, value: u64) -> bool {
        unsafe {
            raw::swiftmmkv_store_set_uint64(self.store, self.key.as_ptr(), value, self.expiry)
        }
    }

    /// Writes an `f32`.
    pub fn set_f32(&mut self, value: f32) -> bool {
        unsafe { raw::swiftmmkv_store_set_float(self.store, self.key.as_ptr(), value, self.expiry) }
    }

    /// Writes an `f64`.
    pub fn set_f64(&mut self, value: f64) -> bool {
        unsafe {
            raw::swiftmmkv_store_set_double(self.store, self.key.as_ptr(), value, self.expiry)
        }
    }

    /// Writes a UTF-8 string. Returns `false` if `value` contains an interior NUL byte.
    pub fn set_str(&mut self, value: &str) -> bool {
        let Some(c_val) = crate::ffi_util::to_cstring(value) else {
            return false;
        };
        unsafe {
            raw::swiftmmkv_store_set_string(
                self.store,
                self.key.as_ptr(),
                c_val.as_ptr(),
                self.expiry,
            )
        }
    }

    /// Writes raw bytes.
    pub fn set_bytes(&mut self, value: &[u8]) -> bool {
        let ptr = if value.is_empty() {
            ptr::null()
        } else {
            value.as_ptr().cast()
        };
        unsafe {
            raw::swiftmmkv_store_set_bytes(
                self.store,
                self.key.as_ptr(),
                ptr,
                value.len(),
                self.expiry,
            )
        }
    }

    /// Writes a list of strings. Returns `false` if any string contains an interior NUL byte.
    pub fn set_strings<S: AsRef<str>>(&mut self, values: impl IntoIterator<Item = S>) -> bool {
        let Some(packed) = pack_strings(values) else {
            return false;
        };
        let ptr = if packed.is_empty() {
            ptr::null()
        } else {
            packed.as_ptr().cast()
        };
        unsafe {
            raw::swiftmmkv_store_set_strings(
                self.store,
                self.key.as_ptr(),
                ptr,
                packed.len(),
                self.expiry,
            )
        }
    }

    /// Writes an integer as a JavaScript-compatible `f64` number.
    ///
    /// Returns `false` if the integer cannot be represented exactly in an `f64` (beyond `±2^53`).
    pub fn set_number<T: SafeNumber>(&mut self, value: T) -> bool {
        let Some(f) = value.to_f64_exact() else {
            return false;
        };
        self.set_f64(f)
    }
}

/// A type that can be read from an MMKV store.
pub trait ReadValue: Sized {
    /// Reads a value of this type from `reader`, returning `None` if missing or invalid.
    fn read(reader: &ValueReader<'_>) -> Option<Self>;
}

/// A type that can be written to an MMKV store.
pub trait WriteValue {
    /// Writes `self` using `writer`, returning whether the store accepted the write.
    fn write(&self, writer: &mut ValueWriter<'_>) -> bool;
}

/// A type that can be both read from and written to an MMKV store.
pub trait Value: ReadValue + WriteValue {}
impl<T: ReadValue + WriteValue> Value for T {}

impl<T: WriteValue + ?Sized> WriteValue for &T {
    fn write(&self, writer: &mut ValueWriter<'_>) -> bool {
        (**self).write(writer)
    }
}

// Built-in primitive implementations

impl ReadValue for bool {
    fn read(reader: &ValueReader<'_>) -> Option<Self> {
        reader.bool()
    }
}
impl WriteValue for bool {
    fn write(&self, writer: &mut ValueWriter<'_>) -> bool {
        writer.set_bool(*self)
    }
}

impl ReadValue for i32 {
    fn read(reader: &ValueReader<'_>) -> Option<Self> {
        reader.i32()
    }
}
impl WriteValue for i32 {
    fn write(&self, writer: &mut ValueWriter<'_>) -> bool {
        writer.set_i32(*self)
    }
}

impl ReadValue for u32 {
    fn read(reader: &ValueReader<'_>) -> Option<Self> {
        reader.u32()
    }
}
impl WriteValue for u32 {
    fn write(&self, writer: &mut ValueWriter<'_>) -> bool {
        writer.set_u32(*self)
    }
}

impl ReadValue for i64 {
    fn read(reader: &ValueReader<'_>) -> Option<Self> {
        reader.i64()
    }
}
impl WriteValue for i64 {
    fn write(&self, writer: &mut ValueWriter<'_>) -> bool {
        writer.set_i64(*self)
    }
}

impl ReadValue for u64 {
    fn read(reader: &ValueReader<'_>) -> Option<Self> {
        reader.u64()
    }
}
impl WriteValue for u64 {
    fn write(&self, writer: &mut ValueWriter<'_>) -> bool {
        writer.set_u64(*self)
    }
}

impl ReadValue for f32 {
    fn read(reader: &ValueReader<'_>) -> Option<Self> {
        reader.f32()
    }
}
impl WriteValue for f32 {
    fn write(&self, writer: &mut ValueWriter<'_>) -> bool {
        writer.set_f32(*self)
    }
}

impl ReadValue for f64 {
    fn read(reader: &ValueReader<'_>) -> Option<Self> {
        reader.f64()
    }
}
impl WriteValue for f64 {
    fn write(&self, writer: &mut ValueWriter<'_>) -> bool {
        writer.set_f64(*self)
    }
}

impl ReadValue for String {
    fn read(reader: &ValueReader<'_>) -> Option<Self> {
        reader.string()
    }
}
impl WriteValue for String {
    fn write(&self, writer: &mut ValueWriter<'_>) -> bool {
        writer.set_str(self)
    }
}
impl WriteValue for str {
    fn write(&self, writer: &mut ValueWriter<'_>) -> bool {
        writer.set_str(self)
    }
}

impl ReadValue for Vec<u8> {
    fn read(reader: &ValueReader<'_>) -> Option<Self> {
        reader.bytes()
    }
}
impl WriteValue for Vec<u8> {
    fn write(&self, writer: &mut ValueWriter<'_>) -> bool {
        writer.set_bytes(self)
    }
}
impl WriteValue for [u8] {
    fn write(&self, writer: &mut ValueWriter<'_>) -> bool {
        writer.set_bytes(self)
    }
}
impl<const N: usize> WriteValue for [u8; N] {
    fn write(&self, writer: &mut ValueWriter<'_>) -> bool {
        writer.set_bytes(self)
    }
}

impl ReadValue for Vec<String> {
    fn read(reader: &ValueReader<'_>) -> Option<Self> {
        reader.strings()
    }
}
impl WriteValue for Vec<String> {
    fn write(&self, writer: &mut ValueWriter<'_>) -> bool {
        writer.set_strings(self)
    }
}
impl WriteValue for [String] {
    fn write(&self, writer: &mut ValueWriter<'_>) -> bool {
        writer.set_strings(self)
    }
}
impl WriteValue for [&str] {
    fn write(&self, writer: &mut ValueWriter<'_>) -> bool {
        writer.set_strings(self)
    }
}
impl<const N: usize> WriteValue for [&str; N] {
    fn write(&self, writer: &mut ValueWriter<'_>) -> bool {
        writer.set_strings(self)
    }
}
impl<const N: usize> WriteValue for [String; N] {
    fn write(&self, writer: &mut ValueWriter<'_>) -> bool {
        writer.set_strings(self)
    }
}

/// Sealed trait for integer types that can be stored as a JavaScript-compatible `f64` via [`Number`].
pub trait SafeNumber: Copy + private::Sealed {
    /// Converts `self` to `f64` if it is exactly representable (within `±2^53`).
    fn to_f64_exact(self) -> Option<f64>;
    /// Converts `v` to `Self` if `v` is a finite whole number within `Self`'s exact range.
    fn from_f64_exact(v: f64) -> Option<Self>;
}

mod private {
    pub trait Sealed {}
    impl Sealed for i32 {}
    impl Sealed for u32 {}
    impl Sealed for i64 {}
    impl Sealed for u64 {}
}

impl SafeNumber for i32 {
    fn to_f64_exact(self) -> Option<f64> {
        Some(f64::from(self))
    }

    fn from_f64_exact(v: f64) -> Option<Self> {
        if !v.is_finite() || v.fract() != 0.0 || v < f64::from(i32::MIN) || v > f64::from(i32::MAX)
        {
            return None;
        }
        Some(v as i32)
    }
}

impl SafeNumber for u32 {
    fn to_f64_exact(self) -> Option<f64> {
        Some(f64::from(self))
    }

    fn from_f64_exact(v: f64) -> Option<Self> {
        if !v.is_finite() || v.fract() != 0.0 || v < 0.0 || v > f64::from(u32::MAX) {
            return None;
        }
        Some(v as u32)
    }
}

impl SafeNumber for i64 {
    fn to_f64_exact(self) -> Option<f64> {
        if (-MAX_SAFE_INT_I64..=MAX_SAFE_INT_I64).contains(&self) {
            Some(self as f64)
        } else {
            None
        }
    }

    fn from_f64_exact(v: f64) -> Option<Self> {
        if !v.is_finite()
            || v.fract() != 0.0
            || !(-MAX_SAFE_INT_F64..=MAX_SAFE_INT_F64).contains(&v)
        {
            return None;
        }
        Some(v as i64)
    }
}

impl SafeNumber for u64 {
    fn to_f64_exact(self) -> Option<f64> {
        if self <= MAX_SAFE_INT_U64 {
            Some(self as f64)
        } else {
            None
        }
    }

    fn from_f64_exact(v: f64) -> Option<Self> {
        if !v.is_finite() || v.fract() != 0.0 || !(0.0..=MAX_SAFE_INT_F64).contains(&v) {
            return None;
        }
        Some(v as u64)
    }
}

/// An integer stored as an `f64` so that JavaScript (`react-native-mmkv`) and Swift's
/// `MMKVNumber` can read and write the same key.
///
/// Values outside IEEE-754 double's exact integer range (`±2^53`) are rejected on write,
/// and non-integral or out-of-range numbers read as `None`.
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct Number<T: SafeNumber>(pub T);

impl<T: SafeNumber> Number<T> {
    /// Creates a new [`Number`].
    pub const fn new(value: T) -> Self {
        Self(value)
    }

    /// Returns the inner integer value.
    pub const fn get(self) -> T {
        self.0
    }
}

impl<T: SafeNumber> From<T> for Number<T> {
    fn from(value: T) -> Self {
        Self(value)
    }
}

impl<T: SafeNumber> ReadValue for Number<T> {
    fn read(reader: &ValueReader<'_>) -> Option<Self> {
        reader.number::<T>().map(Self)
    }
}

impl<T: SafeNumber> WriteValue for Number<T> {
    fn write(&self, writer: &mut ValueWriter<'_>) -> bool {
        writer.set_number(self.0)
    }
}
