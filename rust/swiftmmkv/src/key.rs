use std::borrow::{Borrow, Cow};
use std::fmt;
use std::marker::PhantomData;

use crate::changes::{Subscription, Values};
use crate::converter::Converter;
use crate::expiry::Expiry;
use crate::store::Store;
use crate::value::{ReadValue, ValueWriter, WriteValue};

/// Sealed trait for arguments that can supply a key name (`&str`, `String`, or any typed key).
pub trait AsKeyName: private::Sealed {
    /// Returns the string key name.
    fn as_key_name(&self) -> &str;
}

/// Sealed trait implemented by all typed keys that can be read via [`Store::get_key`].
pub trait ReadableKey: AsKeyName {
    /// The type returned by [`Store::get_key`] and [`ChangeBatch::get_key`](crate::ChangeBatch::get_key).
    type Output;

    #[doc(hidden)]
    fn read_from(&self, store: &Store) -> Self::Output;
}

/// Sealed trait implemented by all typed keys that can be written via [`Store::set_key`].
pub trait WritableKey<V>: AsKeyName {
    /// The type returned by [`Store::set_key`] and [`Store::set_key_with_expiry`].
    type Output;

    #[doc(hidden)]
    fn write_to(&self, store: &Store, value: V, expiry: Expiry) -> Self::Output;
}

/// Sealed trait implemented by all typed keys that support atomic read-modify-write via
/// [`Store::update_key`].
pub trait UpdatableKey: AsKeyName {
    /// Mutable state handed to the update closure (`Option<T>` for optional keys, `T` for defaulted keys).
    type State;
    /// Return type of the update operation (`bool` for direct keys, `Result<bool, E>` for converted keys).
    type Output;

    #[doc(hidden)]
    fn update_in<F>(&self, store: &Store, expiry: Expiry, f: F) -> Self::Output
    where
        F: FnOnce(&mut Self::State);
}

/// Sealed trait implemented by all typed keys that can be observed via [`Store::observe_key`]
/// and [`Store::values_for`].
pub trait ObservableKey: AsKeyName {
    /// The value delivered to observers and [`Values`] streams.
    type Item: Send + 'static;

    #[doc(hidden)]
    fn observe_in<F>(&self, store: &Store, f: F) -> Subscription
    where
        F: Fn(Self::Item) + Send + Sync + 'static;

    #[doc(hidden)]
    fn values_in(&self, store: &Store) -> Values<Self::Item>;
}

/// A typed key pairing a key name with the value type `T`.
///
/// Can be declared as a `const` item with [`Key::new`] or built dynamically with [`Key::owned`].
pub struct Key<T> {
    name: Cow<'static, str>,
    _marker: PhantomData<fn() -> T>,
}

impl<T> Key<T> {
    /// Creates a typed key with a static name (usable in `const` and `static` items).
    pub const fn new(name: &'static str) -> Self {
        Self {
            name: Cow::Borrowed(name),
            _marker: PhantomData,
        }
    }

    /// Creates a typed key with a dynamically constructed name.
    pub fn owned(name: impl Into<String>) -> Self {
        Self {
            name: Cow::Owned(name.into()),
            _marker: PhantomData,
        }
    }

    /// Returns the key's name.
    pub fn name(&self) -> &str {
        &self.name
    }
}

impl<T> Clone for Key<T> {
    fn clone(&self) -> Self {
        Self {
            name: self.name.clone(),
            _marker: PhantomData,
        }
    }
}

impl<T> PartialEq for Key<T> {
    fn eq(&self, other: &Self) -> bool {
        self.name == other.name
    }
}

impl<T> Eq for Key<T> {}

impl<T> std::hash::Hash for Key<T> {
    fn hash<H: std::hash::Hasher>(&self, state: &mut H) {
        self.name.hash(state);
    }
}

impl<T> fmt::Debug for Key<T> {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Key")
            .field("name", &self.name)
            .field("type", &std::any::type_name::<T>())
            .finish()
    }
}

enum DefaultSource<T> {
    Value(T),
    Fn(fn() -> T),
}

impl<T: Clone> DefaultSource<T> {
    fn get(&self) -> T {
        match self {
            Self::Value(v) => v.clone(),
            Self::Fn(f) => f(),
        }
    }

    fn clone_source(&self) -> Self {
        match self {
            Self::Value(v) => Self::Value(v.clone()),
            Self::Fn(f) => Self::Fn(*f),
        }
    }
}

/// A typed key that returns a default value instead of `None` when the key is missing.
pub struct DefaultKey<T> {
    name: Cow<'static, str>,
    default: DefaultSource<T>,
}

impl<T> DefaultKey<T> {
    /// Creates a defaulted key with a static name and constant default value (usable in `const`).
    pub const fn new(name: &'static str, default: T) -> Self {
        Self {
            name: Cow::Borrowed(name),
            default: DefaultSource::Value(default),
        }
    }

    /// Creates a defaulted key with a static name and a function that produces the default
    /// (usable in `const` for non-const types like `String` or `Vec<u8>`).
    pub const fn from_fn(name: &'static str, default: fn() -> T) -> Self {
        Self {
            name: Cow::Borrowed(name),
            default: DefaultSource::Fn(default),
        }
    }

    /// Creates a defaulted key with a dynamic name and a default value.
    pub fn owned(name: impl Into<String>, default: T) -> Self {
        Self {
            name: Cow::Owned(name.into()),
            default: DefaultSource::Value(default),
        }
    }

    /// Creates a defaulted key with a dynamic name and a default factory function.
    pub fn owned_from_fn(name: impl Into<String>, default: fn() -> T) -> Self {
        Self {
            name: Cow::Owned(name.into()),
            default: DefaultSource::Fn(default),
        }
    }

    /// Returns the key's name.
    pub fn name(&self) -> &str {
        &self.name
    }

    /// Returns a fresh copy of the default value.
    pub fn default_value(&self) -> T
    where
        T: Clone,
    {
        self.default.get()
    }
}

impl<T: Clone> Clone for DefaultKey<T> {
    fn clone(&self) -> Self {
        Self {
            name: self.name.clone(),
            default: self.default.clone_source(),
        }
    }
}

impl<T> fmt::Debug for DefaultKey<T> {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("DefaultKey")
            .field("name", &self.name)
            .field("type", &std::any::type_name::<T>())
            .finish()
    }
}

/// A typed key for values serialized through a [`Converter`].
pub struct ConvertedKey<T, C> {
    name: Cow<'static, str>,
    converter: C,
    _marker: PhantomData<fn() -> T>,
}

impl<T, C> ConvertedKey<T, C> {
    /// Creates a converted key with a static name and converter.
    pub const fn new(name: &'static str, converter: C) -> Self {
        Self {
            name: Cow::Borrowed(name),
            converter,
            _marker: PhantomData,
        }
    }

    /// Creates a converted key with a dynamic name and converter.
    pub fn owned(name: impl Into<String>, converter: C) -> Self {
        Self {
            name: Cow::Owned(name.into()),
            converter,
            _marker: PhantomData,
        }
    }

    /// Returns the key's name.
    pub fn name(&self) -> &str {
        &self.name
    }

    /// Returns a reference to the key's converter.
    pub const fn converter(&self) -> &C {
        &self.converter
    }
}

impl<T, C: Clone> Clone for ConvertedKey<T, C> {
    fn clone(&self) -> Self {
        Self {
            name: self.name.clone(),
            converter: self.converter.clone(),
            _marker: PhantomData,
        }
    }
}

impl<T, C> fmt::Debug for ConvertedKey<T, C> {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("ConvertedKey")
            .field("name", &self.name)
            .field("type", &std::any::type_name::<T>())
            .finish()
    }
}

/// A typed key for values serialized through a [`Converter`], with a default when the key is missing.
///
/// A decode failure on a present key is still returned as `Err`.
pub struct DefaultConvertedKey<T, C> {
    name: Cow<'static, str>,
    converter: C,
    default: DefaultSource<T>,
}

impl<T, C> DefaultConvertedKey<T, C> {
    /// Creates a defaulted converted key with a static name, converter, and default value.
    pub const fn new(name: &'static str, converter: C, default: T) -> Self {
        Self {
            name: Cow::Borrowed(name),
            converter,
            default: DefaultSource::Value(default),
        }
    }

    /// Creates a defaulted converted key with a static name, converter, and default factory.
    pub const fn from_fn(name: &'static str, converter: C, default: fn() -> T) -> Self {
        Self {
            name: Cow::Borrowed(name),
            converter,
            default: DefaultSource::Fn(default),
        }
    }

    /// Creates a defaulted converted key with a dynamic name, converter, and default value.
    pub fn owned(name: impl Into<String>, converter: C, default: T) -> Self {
        Self {
            name: Cow::Owned(name.into()),
            converter,
            default: DefaultSource::Value(default),
        }
    }

    /// Creates a defaulted converted key with a dynamic name, converter, and default factory.
    pub fn owned_from_fn(name: impl Into<String>, converter: C, default: fn() -> T) -> Self {
        Self {
            name: Cow::Owned(name.into()),
            converter,
            default: DefaultSource::Fn(default),
        }
    }

    /// Returns the key's name.
    pub fn name(&self) -> &str {
        &self.name
    }

    /// Returns a reference to the key's converter.
    pub const fn converter(&self) -> &C {
        &self.converter
    }

    /// Returns a fresh copy of the default value.
    pub fn default_value(&self) -> T
    where
        T: Clone,
    {
        self.default.get()
    }
}

impl<T: Clone, C: Clone> Clone for DefaultConvertedKey<T, C> {
    fn clone(&self) -> Self {
        Self {
            name: self.name.clone(),
            converter: self.converter.clone(),
            default: self.default.clone_source(),
        }
    }
}

impl<T, C> fmt::Debug for DefaultConvertedKey<T, C> {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("DefaultConvertedKey")
            .field("name", &self.name)
            .field("type", &std::any::type_name::<T>())
            .finish()
    }
}

mod private {
    use super::*;

    pub trait Sealed {}
    impl Sealed for str {}
    impl Sealed for &str {}
    impl Sealed for String {}
    impl Sealed for &String {}
    impl<T> Sealed for Key<T> {}
    impl<T> Sealed for &Key<T> {}
    impl<T> Sealed for DefaultKey<T> {}
    impl<T> Sealed for &DefaultKey<T> {}
    impl<T, C> Sealed for ConvertedKey<T, C> {}
    impl<T, C> Sealed for &ConvertedKey<T, C> {}
    impl<T, C> Sealed for DefaultConvertedKey<T, C> {}
    impl<T, C> Sealed for &DefaultConvertedKey<T, C> {}
}

// AsKeyName implementations

impl AsKeyName for str {
    fn as_key_name(&self) -> &str {
        self
    }
}
impl AsKeyName for &str {
    fn as_key_name(&self) -> &str {
        self
    }
}
impl AsKeyName for String {
    fn as_key_name(&self) -> &str {
        self
    }
}
impl AsKeyName for &String {
    fn as_key_name(&self) -> &str {
        self
    }
}
impl<T> AsKeyName for Key<T> {
    fn as_key_name(&self) -> &str {
        self.name()
    }
}
impl<T> AsKeyName for &Key<T> {
    fn as_key_name(&self) -> &str {
        self.name()
    }
}
impl<T> AsKeyName for DefaultKey<T> {
    fn as_key_name(&self) -> &str {
        self.name()
    }
}
impl<T> AsKeyName for &DefaultKey<T> {
    fn as_key_name(&self) -> &str {
        self.name()
    }
}
impl<T, C> AsKeyName for ConvertedKey<T, C> {
    fn as_key_name(&self) -> &str {
        self.name()
    }
}
impl<T, C> AsKeyName for &ConvertedKey<T, C> {
    fn as_key_name(&self) -> &str {
        self.name()
    }
}
impl<T, C> AsKeyName for DefaultConvertedKey<T, C> {
    fn as_key_name(&self) -> &str {
        self.name()
    }
}
impl<T, C> AsKeyName for &DefaultConvertedKey<T, C> {
    fn as_key_name(&self) -> &str {
        self.name()
    }
}

// KeyWrite<T> implementations (note: KeyWrite is not sealed on user T so user Value types work!)
mod key_write_seal {
    pub trait KeyWriteSealed<T> {}
    impl<T: crate::value::WriteValue> KeyWriteSealed<T> for T {}
    impl<T: crate::value::WriteValue> KeyWriteSealed<T> for &T {}
    impl KeyWriteSealed<String> for &str {}
    impl KeyWriteSealed<Vec<u8>> for &[u8] {}
    impl<const N: usize> KeyWriteSealed<Vec<u8>> for [u8; N] {}
    impl<const N: usize> KeyWriteSealed<Vec<u8>> for &[u8; N] {}
    impl KeyWriteSealed<Vec<String>> for &[&str] {}
    impl<const N: usize> KeyWriteSealed<Vec<String>> for [&str; N] {}
    impl<const N: usize> KeyWriteSealed<Vec<String>> for &[&str; N] {}
    impl KeyWriteSealed<Vec<String>> for &[String] {}
}

/// Trait for values accepted by [`Store::set_key`] for a [`Key<T>`] or [`DefaultKey<T>`].
///
/// Accepts owned `T`, `&T`, and borrowed equivalents (`&str` for `Key<String>`, `&[u8]` for
/// `Key<Vec<u8>>`, `&[&str]` / `&[String]` for `Key<Vec<String>>`).
pub trait IntoKeyWrite<T>: key_write_seal::KeyWriteSealed<T> {
    #[doc(hidden)]
    fn write_value(&self, writer: &mut ValueWriter<'_>) -> bool;
}

impl<T: WriteValue> IntoKeyWrite<T> for T {
    fn write_value(&self, writer: &mut ValueWriter<'_>) -> bool {
        self.write(writer)
    }
}
impl<T: WriteValue> IntoKeyWrite<T> for &T {
    fn write_value(&self, writer: &mut ValueWriter<'_>) -> bool {
        (**self).write(writer)
    }
}
impl IntoKeyWrite<String> for &str {
    fn write_value(&self, writer: &mut ValueWriter<'_>) -> bool {
        writer.set_str(self)
    }
}
impl IntoKeyWrite<Vec<u8>> for &[u8] {
    fn write_value(&self, writer: &mut ValueWriter<'_>) -> bool {
        writer.set_bytes(self)
    }
}
impl<const N: usize> IntoKeyWrite<Vec<u8>> for [u8; N] {
    fn write_value(&self, writer: &mut ValueWriter<'_>) -> bool {
        writer.set_bytes(self)
    }
}
impl<const N: usize> IntoKeyWrite<Vec<u8>> for &[u8; N] {
    fn write_value(&self, writer: &mut ValueWriter<'_>) -> bool {
        writer.set_bytes(*self)
    }
}
impl IntoKeyWrite<Vec<String>> for &[&str] {
    fn write_value(&self, writer: &mut ValueWriter<'_>) -> bool {
        writer.set_strings(*self)
    }
}
impl<const N: usize> IntoKeyWrite<Vec<String>> for [&str; N] {
    fn write_value(&self, writer: &mut ValueWriter<'_>) -> bool {
        writer.set_strings(self)
    }
}
impl<const N: usize> IntoKeyWrite<Vec<String>> for &[&str; N] {
    fn write_value(&self, writer: &mut ValueWriter<'_>) -> bool {
        writer.set_strings(*self)
    }
}
impl IntoKeyWrite<Vec<String>> for &[String] {
    fn write_value(&self, writer: &mut ValueWriter<'_>) -> bool {
        writer.set_strings(*self)
    }
}

// ReadableKey implementations

impl<T: ReadValue> ReadableKey for Key<T> {
    type Output = Option<T>;

    fn read_from(&self, store: &Store) -> Self::Output {
        store.get::<T>(self.name())
    }
}

impl<T: ReadValue + Clone> ReadableKey for DefaultKey<T> {
    type Output = T;

    fn read_from(&self, store: &Store) -> Self::Output {
        store
            .get::<T>(self.name())
            .unwrap_or_else(|| self.default_value())
    }
}

impl<T, C: Converter<T>> ReadableKey for ConvertedKey<T, C> {
    type Output = Result<Option<T>, C::Error>;

    fn read_from(&self, store: &Store) -> Self::Output {
        store.get_converted(self.name(), &self.converter)
    }
}

impl<T: Clone, C: Converter<T>> ReadableKey for DefaultConvertedKey<T, C> {
    type Output = Result<T, C::Error>;

    fn read_from(&self, store: &Store) -> Self::Output {
        match store.get_converted(self.name(), &self.converter)? {
            Some(v) => Ok(v),
            None => Ok(self.default_value()),
        }
    }
}

// WritableKey implementations

impl<T, V: IntoKeyWrite<T>> WritableKey<V> for Key<T> {
    type Output = bool;

    fn write_to(&self, store: &Store, value: V, expiry: Expiry) -> Self::Output {
        store.write_with(self.name(), expiry, |w| value.write_value(w))
    }
}

impl<T, V: IntoKeyWrite<T>> WritableKey<V> for DefaultKey<T> {
    type Output = bool;

    fn write_to(&self, store: &Store, value: V, expiry: Expiry) -> Self::Output {
        store.write_with(self.name(), expiry, |w| value.write_value(w))
    }
}

impl<T, C: Converter<T>, V: Borrow<T>> WritableKey<V> for ConvertedKey<T, C> {
    type Output = Result<bool, C::Error>;

    fn write_to(&self, store: &Store, value: V, expiry: Expiry) -> Self::Output {
        store.set_converted_with_expiry(self.name(), value.borrow(), &self.converter, expiry)
    }
}

impl<T, C: Converter<T>, V: Borrow<T>> WritableKey<V> for DefaultConvertedKey<T, C> {
    type Output = Result<bool, C::Error>;

    fn write_to(&self, store: &Store, value: V, expiry: Expiry) -> Self::Output {
        store.set_converted_with_expiry(self.name(), value.borrow(), &self.converter, expiry)
    }
}

// UpdatableKey implementations

impl<T: ReadValue + WriteValue> UpdatableKey for Key<T> {
    type State = Option<T>;
    type Output = bool;

    fn update_in<F>(&self, store: &Store, expiry: Expiry, f: F) -> Self::Output
    where
        F: FnOnce(&mut Self::State),
    {
        store.update_with_expiry::<T>(self.name(), expiry, |cur| {
            let mut val = cur;
            f(&mut val);
            val
        })
    }
}

impl<T: ReadValue + WriteValue + Clone> UpdatableKey for DefaultKey<T> {
    type State = T;
    type Output = bool;

    fn update_in<F>(&self, store: &Store, expiry: Expiry, f: F) -> Self::Output
    where
        F: FnOnce(&mut Self::State),
    {
        let Some(guard) = store.lock() else {
            return false;
        };
        let mut val = guard.get_key(self);
        f(&mut val);
        guard.set_with_expiry(self.name(), &val, expiry)
    }
}

impl<T, C: Converter<T>> UpdatableKey for ConvertedKey<T, C> {
    type State = Option<T>;
    type Output = Result<bool, C::Error>;

    fn update_in<F>(&self, store: &Store, expiry: Expiry, f: F) -> Self::Output
    where
        F: FnOnce(&mut Self::State),
    {
        store.update_converted_with_expiry(self.name(), &self.converter, expiry, |cur| {
            let mut val = cur;
            f(&mut val);
            val
        })
    }
}

impl<T: Clone, C: Converter<T>> UpdatableKey for DefaultConvertedKey<T, C> {
    type State = T;
    type Output = Result<bool, C::Error>;

    fn update_in<F>(&self, store: &Store, expiry: Expiry, f: F) -> Self::Output
    where
        F: FnOnce(&mut Self::State),
    {
        let Some(guard) = store.lock() else {
            return Ok(false);
        };
        let mut val = guard.get_key(self)?;
        f(&mut val);
        guard.set_converted_with_expiry(self.name(), &val, &self.converter, expiry)
    }
}

// ObservableKey implementations

impl<T: ReadValue + Send + 'static> ObservableKey for Key<T> {
    type Item = Option<T>;

    fn observe_in<F>(&self, store: &Store, f: F) -> Subscription
    where
        F: Fn(Self::Item) + Send + Sync + 'static,
    {
        store.observe::<T>(self.name(), f)
    }

    fn values_in(&self, store: &Store) -> Values<Self::Item> {
        store.values::<T>(self.name())
    }
}

impl<T: ReadValue + Clone + Send + Sync + 'static> ObservableKey for DefaultKey<T> {
    type Item = T;

    fn observe_in<F>(&self, store: &Store, f: F) -> Subscription
    where
        F: Fn(Self::Item) + Send + Sync + 'static,
    {
        let key = self.clone();
        store.observe_with(self.name(), move |s| s.get_key(&key), f)
    }

    fn values_in(&self, store: &Store) -> Values<Self::Item> {
        let key = self.clone();
        store.values_with(self.name(), move |s| s.get_key(&key))
    }
}

impl<T, C> ObservableKey for ConvertedKey<T, C>
where
    T: Send + 'static,
    C: Converter<T> + Clone + Send + Sync + 'static,
    C::Error: Send + 'static,
{
    type Item = Result<Option<T>, C::Error>;

    fn observe_in<F>(&self, store: &Store, f: F) -> Subscription
    where
        F: Fn(Self::Item) + Send + Sync + 'static,
    {
        let key = self.clone();
        store.observe_with(self.name(), move |s| s.get_key(&key), f)
    }

    fn values_in(&self, store: &Store) -> Values<Self::Item> {
        let key = self.clone();
        store.values_with(self.name(), move |s| s.get_key(&key))
    }
}

impl<T, C> ObservableKey for DefaultConvertedKey<T, C>
where
    T: Clone + Send + Sync + 'static,
    C: Converter<T> + Clone + Send + Sync + 'static,
    C::Error: Send + 'static,
{
    type Item = Result<T, C::Error>;

    fn observe_in<F>(&self, store: &Store, f: F) -> Subscription
    where
        F: Fn(Self::Item) + Send + Sync + 'static,
    {
        let key = self.clone();
        store.observe_with(self.name(), move |s| s.get_key(&key), f)
    }

    fn values_in(&self, store: &Store) -> Values<Self::Item> {
        let key = self.clone();
        store.values_with(self.name(), move |s| s.get_key(&key))
    }
}
