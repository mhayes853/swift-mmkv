use crate::value::{ValueReader, ValueWriter};

/// Encodes and decodes values of type `T` using a caller-chosen serialization format.
///
/// Use [`TextConverter`] for string-based formats (such as JSON) or [`BytesConverter`] for
/// binary formats (such as `postcard`, `bincode`, or `prost`), or implement this trait directly
/// for full access to [`ValueReader`] and [`ValueWriter`].
pub trait Converter<T> {
    /// Serialization or deserialization error type.
    type Error;

    /// Encodes `value` and writes it using `writer`.
    ///
    /// Returns `Ok(true)` if the value was encoded and stored, `Ok(false)` if the store rejected
    /// the write, or `Err(err)` if encoding failed.
    fn write(&self, value: &T, writer: &mut ValueWriter<'_>) -> Result<bool, Self::Error>;

    /// Reads and decodes a value from `reader`.
    ///
    /// Returns `Ok(None)` when the key has no value, `Ok(Some(v))` on success, or `Err(err)` if
    /// decoding failed.
    fn read(&self, reader: &ValueReader<'_>) -> Result<Option<T>, Self::Error>;
}

impl<T, C: Converter<T> + ?Sized> Converter<T> for &C {
    type Error = C::Error;

    fn write(&self, value: &T, writer: &mut ValueWriter<'_>) -> Result<bool, Self::Error> {
        (**self).write(value, writer)
    }

    fn read(&self, reader: &ValueReader<'_>) -> Result<Option<T>, Self::Error> {
        (**self).read(reader)
    }
}

/// A [`Converter`] that stores values as UTF-8 strings (for example with `serde_json`).
#[derive(Debug, Clone, Copy)]
pub struct TextConverter<FE, FD> {
    encode: FE,
    decode: FD,
}

impl<FE, FD> TextConverter<FE, FD> {
    /// Creates a [`TextConverter`] from an encoder (`&T -> Result<String, E>`) and a decoder
    /// (`&str -> Result<T, E>`).
    pub const fn new(encode: FE, decode: FD) -> Self {
        Self { encode, decode }
    }
}

impl<T, E, FE, FD> Converter<T> for TextConverter<FE, FD>
where
    FE: Fn(&T) -> Result<String, E>,
    FD: Fn(&str) -> Result<T, E>,
{
    type Error = E;

    fn write(&self, value: &T, writer: &mut ValueWriter<'_>) -> Result<bool, Self::Error> {
        let encoded = (self.encode)(value)?;
        Ok(writer.set_str(&encoded))
    }

    fn read(&self, reader: &ValueReader<'_>) -> Result<Option<T>, Self::Error> {
        let Some(text) = reader.string() else {
            return Ok(None);
        };
        (self.decode)(&text).map(Some)
    }
}

/// A [`Converter`] that stores values as raw bytes (for example with `postcard` or `bincode`).
#[derive(Debug, Clone, Copy)]
pub struct BytesConverter<FE, FD> {
    encode: FE,
    decode: FD,
}

impl<FE, FD> BytesConverter<FE, FD> {
    /// Creates a [`BytesConverter`] from an encoder (`&T -> Result<Vec<u8>, E>`) and a decoder
    /// (`&[u8] -> Result<T, E>`).
    pub const fn new(encode: FE, decode: FD) -> Self {
        Self { encode, decode }
    }
}

impl<T, E, FE, FD> Converter<T> for BytesConverter<FE, FD>
where
    FE: Fn(&T) -> Result<Vec<u8>, E>,
    FD: Fn(&[u8]) -> Result<T, E>,
{
    type Error = E;

    fn write(&self, value: &T, writer: &mut ValueWriter<'_>) -> Result<bool, Self::Error> {
        let encoded = (self.encode)(value)?;
        Ok(writer.set_bytes(&encoded))
    }

    fn read(&self, reader: &ValueReader<'_>) -> Result<Option<T>, Self::Error> {
        let Some(bytes) = reader.bytes() else {
            return Ok(None);
        };
        (self.decode)(&bytes).map(Some)
    }
}
