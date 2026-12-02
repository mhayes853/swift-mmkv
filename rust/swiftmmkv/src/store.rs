use std::cell::RefCell;
use std::collections::{HashMap, HashSet};
use std::ffi::c_void;
use std::fmt;
use std::marker::PhantomData;
use std::ops::Deref;
use std::path::{Path, PathBuf};
use std::ptr::{self, NonNull};
use std::sync::{Arc, Mutex};

use swiftmmkv_sys as raw;

use crate::changes::{
    change_trampoline, release_context, ChangeBatch, ChangeCallbackContext, Changes, Subscription,
    Values,
};
use crate::config::{Config, Encryption};
use crate::converter::Converter;
use crate::error::{Error, Result};
use crate::expiry::Expiry;
use crate::ffi_util::{
    check_abi_version, pack_strings, path_to_cstring, read_packed_strings_buffer, to_cstring,
};
use crate::key::{AsKeyName, ObservableKey, ReadableKey, UpdatableKey, WritableKey};
use crate::value::{ReadValue, ValueReader, ValueWriter, WriteValue};

#[derive(Debug, Clone, PartialEq, Eq, Hash)]
struct StoreIdentity {
    directory: PathBuf,
    id: String,
}

impl StoreIdentity {
    fn from_config(config: &Config) -> Self {
        let dir = std::fs::canonicalize(config.directory())
            .unwrap_or_else(|_| config.directory().to_path_buf());
        Self {
            directory: dir,
            id: config.id_str().to_string(),
        }
    }
}

thread_local! {
    static LOCKED_STORES: RefCell<HashMap<StoreIdentity, usize>> = RefCell::new(HashMap::new());
}

fn increment_lock_depth(id: &StoreIdentity) {
    LOCKED_STORES.with(|map| {
        let mut map = map.borrow_mut();
        *map.entry(id.clone()).or_insert(0) += 1;
    });
}

fn decrement_lock_depth(id: &StoreIdentity) {
    LOCKED_STORES.with(|map| {
        let mut map = map.borrow_mut();
        if let Some(depth) = map.get_mut(id) {
            if *depth <= 1 {
                map.remove(id);
            } else {
                *depth -= 1;
            }
        }
    });
}

fn is_locked_on_current_thread(id: &StoreIdentity) -> bool {
    LOCKED_STORES.with(|map| map.borrow().get(id).copied().unwrap_or(0) > 0)
}

pub(crate) struct StoreInner {
    ptr: NonNull<raw::swiftmmkv_store>,
    identity: StoreIdentity,
    detached_subscriptions: Mutex<Vec<*mut raw::swiftmmkv_subscription>>,
}

// SAFETY: `swiftmmkv.h` guarantees every function on `swiftmmkv_store` is thread-safe unless
// explicitly noted (exclusive lock thread affinity and close/suspend inside lock, which this
// crate enforces).
unsafe impl Send for StoreInner {}
unsafe impl Sync for StoreInner {}

impl StoreInner {
    pub(crate) fn retain_detached_subscription(&self, sub: *mut raw::swiftmmkv_subscription) {
        self.detached_subscriptions
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .push(sub);
    }
}

impl Drop for StoreInner {
    fn drop(&mut self) {
        // Release any detached C subscription handles before destroying the store handle.
        let subs = self
            .detached_subscriptions
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        for &sub in subs.iter() {
            // SAFETY: Each detached subscription pointer was validly allocated and never cancelled.
            unsafe { raw::swiftmmkv_subscription_cancel(sub) };
        }
        drop(subs);

        // SAFETY: `self.ptr` is uniquely owned by this `StoreInner` and has not been destroyed.
        unsafe { raw::swiftmmkv_store_destroy(self.ptr.as_ptr()) };
    }
}

/// An open handle to an MMKV key-value store.
///
/// `Store` is cheaply cloneable (`Arc`-backed) and safe to share across threads (`Send + Sync`).
/// Handles opened over the same files share their contents and listeners.
///
/// Dropping the last clone frees the C handle without closing the store's files. Call
/// [`Store::close`] explicitly to release the store's memory and files so it can be removed or
/// restored over. A closed store remains usable: reads return `None`, writes return `false`, and
/// fallible operations return [`Error::StoreIsClosed`].
#[derive(Clone)]
pub struct Store {
    inner: Arc<StoreInner>,
}

impl fmt::Debug for Store {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Store")
            .field("directory", &self.inner.identity.directory)
            .field("id", &self.inner.identity.id)
            .field("closed", &self.is_closed())
            .field("suspended", &self.is_suspended())
            .finish()
    }
}

impl Store {
    /// Opens a store described by `config`.
    pub fn open(config: &Config) -> Result<Self> {
        check_abi_version()?;
        let raw_cfg = config.to_raw()?;
        let mut out_store: *mut raw::swiftmmkv_store = ptr::null_mut();
        // SAFETY: `raw_cfg.0` is valid and `out_store` is a valid out pointer.
        let status = unsafe { raw::swiftmmkv_store_open(raw_cfg.0, &mut out_store) };
        Error::from_status(status)?;
        let ptr = NonNull::new(out_store).ok_or(Error::OpenFailed)?;
        // Canonicalize after open because open creates the directory if it did not exist.
        let identity = StoreIdentity::from_config(config);
        Ok(Self {
            inner: Arc::new(StoreInner {
                ptr,
                identity,
                detached_subscriptions: Mutex::new(Vec::new()),
            }),
        })
    }

    /// Opens a single-process store in a fresh temporary directory.
    pub fn open_temporary() -> Result<Self> {
        let config = Config::temporary();
        Self::open(&config)
    }

    #[inline]
    pub(crate) fn as_raw(&self) -> *mut raw::swiftmmkv_store {
        self.inner.ptr.as_ptr()
    }

    // MARK: - Reads & Writes (String Keys)

    /// Writes `value` under `key` using the store's configured default expiry.
    ///
    /// Returns `false` if the store rejected the write (e.g., empty key, read-only, suspended,
    /// closed, exceeds `item_size_limit`) or if `key` or a string value contains an interior NUL.
    pub fn set<V: WriteValue>(&self, key: &str, value: V) -> bool {
        self.set_with_expiry(key, value, Expiry::DEFAULT)
    }

    /// Writes `value` under `key` with an explicit [`Expiry`].
    pub fn set_with_expiry<V: WriteValue>(&self, key: &str, value: V, expiry: Expiry) -> bool {
        self.write_with(key, expiry, |writer| value.write(writer))
    }

    pub(crate) fn write_with<F>(&self, key: &str, expiry: Expiry, f: F) -> bool
    where
        F: FnOnce(&mut ValueWriter<'_>) -> bool,
    {
        let Some(c_key) = to_cstring(key) else {
            return false;
        };
        let mut writer = ValueWriter::new(self.as_raw(), &c_key, expiry);
        f(&mut writer)
    }

    /// Reads the value stored under `key` as type `V`.
    ///
    /// MMKV stores no type metadata, so read a key as the type it was written with.
    /// Returns `None` if the key has no value or the store is suspended or closed.
    pub fn get<V: ReadValue>(&self, key: &str) -> Option<V> {
        let c_key = to_cstring(key)?;
        let reader = ValueReader::new(self.as_raw(), &c_key);
        V::read(&reader)
    }

    /// Returns the length in bytes of the string or byte slice stored under `key`, without reading it.
    pub fn value_size(&self, key: &str) -> Option<usize> {
        let c_key = to_cstring(key)?;
        let mut out_size: usize = 0;
        // SAFETY: `self.as_raw()` and `c_key` are valid.
        unsafe { raw::swiftmmkv_store_value_size(self.as_raw(), c_key.as_ptr(), &mut out_size) }
            .then_some(out_size)
    }

    /// Reads raw bytes stored under `key` into `dst`, reusing its buffer capacity.
    ///
    /// Returns `Some(len)` if the key existed, or `None` (clearing `dst`) if missing.
    pub fn get_bytes_into(&self, key: &str, dst: &mut Vec<u8>) -> Option<usize> {
        let Some(c_key) = to_cstring(key) else {
            dst.clear();
            return None;
        };
        let reader = ValueReader::new(self.as_raw(), &c_key);
        reader.bytes_into(dst)
    }

    /// Atomically reads `key`, passes `Option<V>` to `f`, and writes back `Some(v)` or removes
    /// the key on `None`, all under one exclusive lock.
    ///
    /// Returns `false` if the store is suspended or closed (without running `f`), or if the write
    /// was rejected.
    pub fn update<V: ReadValue + WriteValue>(
        &self,
        key: &str,
        f: impl FnOnce(Option<V>) -> Option<V>,
    ) -> bool {
        self.update_with_expiry(key, Expiry::DEFAULT, f)
    }

    /// Like [`Store::update`], with an explicit [`Expiry`] applied to the written value.
    pub fn update_with_expiry<V: ReadValue + WriteValue>(
        &self,
        key: &str,
        expiry: Expiry,
        f: impl FnOnce(Option<V>) -> Option<V>,
    ) -> bool {
        let Some(guard) = self.lock() else {
            return false;
        };
        let current = guard.get::<V>(key);
        match f(current) {
            Some(next) => guard.set_with_expiry(key, next, expiry),
            None => {
                guard.remove(key);
                true
            }
        }
    }

    // MARK: - Converter Reads & Writes

    /// Encodes and stores `value` under `key` using `converter` and the store's default expiry.
    pub fn set_converted<T, C: Converter<T>>(
        &self,
        key: &str,
        value: &T,
        converter: &C,
    ) -> std::result::Result<bool, C::Error> {
        self.set_converted_with_expiry(key, value, converter, Expiry::DEFAULT)
    }

    /// Encodes and stores `value` under `key` using `converter` and an explicit [`Expiry`].
    pub fn set_converted_with_expiry<T, C: Converter<T>>(
        &self,
        key: &str,
        value: &T,
        converter: &C,
        expiry: Expiry,
    ) -> std::result::Result<bool, C::Error> {
        let Some(c_key) = to_cstring(key) else {
            return Ok(false);
        };
        let mut writer = ValueWriter::new(self.as_raw(), &c_key, expiry);
        converter.write(value, &mut writer)
    }

    /// Reads and decodes the value stored under `key` using `converter`.
    ///
    /// Returns `Ok(None)` if the key is missing; `Err(err)` if decoding fails.
    pub fn get_converted<T, C: Converter<T>>(
        &self,
        key: &str,
        converter: &C,
    ) -> std::result::Result<Option<T>, C::Error> {
        let Some(c_key) = to_cstring(key) else {
            return Ok(None);
        };
        let reader = ValueReader::new(self.as_raw(), &c_key);
        converter.read(&reader)
    }

    /// Atomically reads, transforms, and writes back a converted value under one exclusive lock.
    pub fn update_converted<T, C: Converter<T>>(
        &self,
        key: &str,
        converter: &C,
        f: impl FnOnce(Option<T>) -> Option<T>,
    ) -> std::result::Result<bool, C::Error> {
        self.update_converted_with_expiry(key, converter, Expiry::DEFAULT, f)
    }

    /// Like [`Store::update_converted`], with an explicit [`Expiry`].
    pub fn update_converted_with_expiry<T, C: Converter<T>>(
        &self,
        key: &str,
        converter: &C,
        expiry: Expiry,
        f: impl FnOnce(Option<T>) -> Option<T>,
    ) -> std::result::Result<bool, C::Error> {
        let Some(guard) = self.lock() else {
            return Ok(false);
        };
        let current = guard.get_converted(key, converter)?;
        match f(current) {
            Some(next) => guard.set_converted_with_expiry(key, &next, converter, expiry),
            None => {
                guard.remove(key);
                Ok(true)
            }
        }
    }

    // MARK: - Typed Keys

    /// Reads the value for a typed key ([`Key`](crate::Key), [`DefaultKey`](crate::DefaultKey),
    /// [`ConvertedKey`](crate::ConvertedKey), or [`DefaultConvertedKey`](crate::DefaultConvertedKey)).
    pub fn get_key<K: ReadableKey>(&self, key: &K) -> K::Output {
        key.read_from(self)
    }

    /// Writes `value` for a typed key using the store's configured default expiry.
    pub fn set_key<K: WritableKey<V>, V>(&self, key: &K, value: V) -> K::Output {
        key.write_to(self, value, Expiry::DEFAULT)
    }

    /// Writes `value` for a typed key with an explicit [`Expiry`].
    pub fn set_key_with_expiry<K: WritableKey<V>, V>(
        &self,
        key: &K,
        value: V,
        expiry: Expiry,
    ) -> K::Output {
        key.write_to(self, value, expiry)
    }

    /// Atomically reads, mutates in place, and writes back a typed key under one exclusive lock.
    pub fn update_key<K: UpdatableKey>(&self, key: &K, f: impl FnOnce(&mut K::State)) -> K::Output {
        key.update_in(self, Expiry::DEFAULT, f)
    }

    /// Like [`Store::update_key`], with an explicit [`Expiry`].
    pub fn update_key_with_expiry<K: UpdatableKey>(
        &self,
        key: &K,
        expiry: Expiry,
        f: impl FnOnce(&mut K::State),
    ) -> K::Output {
        key.update_in(self, expiry, f)
    }

    /// Subscribes to changes of a typed key, invoking `f` immediately with the current value
    /// (unless suspended or closed) and again after each change.
    pub fn observe_key<K: ObservableKey>(
        &self,
        key: &K,
        f: impl Fn(K::Item) + Send + Sync + 'static,
    ) -> Subscription {
        key.observe_in(self, f)
    }

    /// Returns a [`Values`] iterator/stream following a typed key's values.
    pub fn values_for<K: ObservableKey>(&self, key: &K) -> Values<K::Item> {
        key.values_in(self)
    }

    // MARK: - Keys & Removal

    /// Returns whether `key` currently has a value in the store.
    ///
    /// Accepts `&str`, `String`, or any typed key.
    pub fn contains(&self, key: impl AsKeyName) -> bool {
        let Some(c_key) = to_cstring(key.as_key_name()) else {
            return false;
        };
        unsafe { raw::swiftmmkv_store_contains(self.as_raw(), c_key.as_ptr()) }
    }

    /// Returns the number of keys currently stored.
    pub fn len(&self) -> usize {
        unsafe { raw::swiftmmkv_store_count(self.as_raw()) }
    }

    /// Returns `true` if the store contains no keys.
    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }

    /// Returns all keys currently in the store.
    pub fn keys(&self) -> HashSet<String> {
        read_packed_strings_buffer(|buf, cap, out_size, out_count| {
            unsafe { raw::swiftmmkv_store_keys(self.as_raw(), buf, cap, out_size, out_count) };
            true
        })
        .unwrap_or_default()
        .into_iter()
        .collect()
    }

    /// Returns `prefix` (if present) and every key under it separated by `"."`.
    pub fn keys_under(&self, prefix: &str) -> HashSet<String> {
        self.keys_under_inner(prefix, None)
    }

    /// Returns `prefix` (if present) and every key under it separated by `separator`.
    pub fn keys_under_with_separator(&self, prefix: &str, separator: &str) -> HashSet<String> {
        self.keys_under_inner(prefix, Some(separator))
    }

    fn keys_under_inner(&self, prefix: &str, separator: Option<&str>) -> HashSet<String> {
        let Some(c_prefix) = to_cstring(prefix) else {
            return HashSet::new();
        };
        let c_sep = match separator {
            Some(sep) => match to_cstring(sep) {
                Some(s) => Some(s),
                None => return HashSet::new(),
            },
            None => None,
        };
        let sep_ptr = c_sep.as_ref().map_or(ptr::null(), |s| s.as_ptr());
        read_packed_strings_buffer(|buf, cap, out_size, out_count| {
            unsafe {
                raw::swiftmmkv_store_keys_under(
                    self.as_raw(),
                    c_prefix.as_ptr(),
                    sep_ptr,
                    buf,
                    cap,
                    out_size,
                    out_count,
                );
            }
            true
        })
        .unwrap_or_default()
        .into_iter()
        .collect()
    }

    /// Removes `key` and its value, returning whether a value existed and was removed.
    ///
    /// Accepts `&str`, `String`, or any typed key.
    pub fn remove(&self, key: impl AsKeyName) -> bool {
        let Some(c_key) = to_cstring(key.as_key_name()) else {
            return false;
        };
        unsafe { raw::swiftmmkv_store_remove(self.as_raw(), c_key.as_ptr()) }
    }

    /// Removes all keys in `keys` in a single operation.
    ///
    /// Keys containing an interior NUL byte are skipped.
    pub fn remove_many<S: AsRef<str>>(&self, keys: impl IntoIterator<Item = S>) {
        let filtered: Vec<String> = keys
            .into_iter()
            .filter(|s| !s.as_ref().as_bytes().contains(&0))
            .map(|s| s.as_ref().to_string())
            .collect();
        let Some(packed) = pack_strings(&filtered) else {
            return;
        };
        let ptr = if packed.is_empty() {
            ptr::null()
        } else {
            packed.as_ptr().cast()
        };
        unsafe { raw::swiftmmkv_store_remove_many(self.as_raw(), ptr, packed.len()) };
    }

    /// Removes `prefix` and every key under it separated by `"."`.
    pub fn remove_under(&self, prefix: &str) {
        self.remove_under_inner(prefix, None);
    }

    /// Removes `prefix` and every key under it separated by `separator`.
    pub fn remove_under_with_separator(&self, prefix: &str, separator: &str) {
        self.remove_under_inner(prefix, Some(separator));
    }

    fn remove_under_inner(&self, prefix: &str, separator: Option<&str>) {
        let Some(c_prefix) = to_cstring(prefix) else {
            return;
        };
        let c_sep = match separator {
            Some(sep) => match to_cstring(sep) {
                Some(s) => Some(s),
                None => return,
            },
            None => None,
        };
        let sep_ptr = c_sep.as_ref().map_or(ptr::null(), |s| s.as_ptr());
        unsafe { raw::swiftmmkv_store_remove_under(self.as_raw(), c_prefix.as_ptr(), sep_ptr) };
    }

    /// Removes every key and value from the store.
    ///
    /// When `keeping_capacity` is `true`, the backing file keeps its current size (faster and
    /// avoids regrowing). When `false`, the file shrinks back to its initial size.
    pub fn remove_all(&self, keeping_capacity: bool) {
        unsafe { raw::swiftmmkv_store_remove_all(self.as_raw(), keeping_capacity) };
    }

    /// Copies every key and value from `source` into `self`, replacing existing keys, and
    /// returns the number of keys copied.
    pub fn import_all(&self, source: &Store) -> usize {
        unsafe { raw::swiftmmkv_store_import_all(self.as_raw(), source.as_raw()) }
    }

    // MARK: - Exclusive Access

    /// Acquires exclusive access to the store for the current OS thread, returning an RAII guard.
    ///
    /// Returns `None` if the store is suspended or closed (took nothing).
    ///
    /// The returned [`ExclusiveGuard`] is `!Send` and `!Sync`, so Rust prevents moving it across
    /// threads or holding it across `.await` points on multi-threaded runtimes. The lock is
    /// recursive on the same OS thread, and listeners receive one coalesced batch when the
    /// outermost guard unlocks.
    pub fn lock(&self) -> Option<ExclusiveGuard<'_>> {
        // SAFETY: `self.as_raw()` is valid.
        let acquired = unsafe { raw::swiftmmkv_store_lock_exclusive(self.as_raw()) };
        if !acquired {
            return None;
        }
        increment_lock_depth(&self.inner.identity);
        Some(ExclusiveGuard {
            store: self,
            unlocked: false,
            _not_send_sync: PhantomData,
        })
    }

    /// Runs `f` with exclusive access to the store, returning `None` (without calling `f`) if the
    /// store is suspended or closed.
    pub fn with_lock<R>(&self, f: impl FnOnce(&Store) -> R) -> Option<R> {
        let guard = self.lock()?;
        Some(f(&guard))
    }

    // MARK: - Changes & Subscriptions

    /// Subscribes to every operation that changes the store.
    ///
    /// Dropping the returned [`Subscription`] cancels it; call [`Subscription::detach`] to keep
    /// it alive for the lifetime of the store.
    pub fn subscribe(
        &self,
        on_change: impl Fn(ChangeBatch) + Send + Sync + 'static,
    ) -> Subscription {
        self.subscribe_raw(None, None, on_change, None)
    }

    /// Subscribes to operations that may have changed `key` (including external changes).
    ///
    /// Accepts `&str`, `String`, or any typed key.
    pub fn subscribe_key(
        &self,
        key: impl AsKeyName,
        on_change: impl Fn(ChangeBatch) + Send + Sync + 'static,
    ) -> Subscription {
        self.subscribe_raw(Some(key.as_key_name()), None, on_change, None)
    }

    /// Subscribes to operations that may have changed `prefix` or any key under it separated by
    /// `"."` (including external changes).
    pub fn subscribe_under(
        &self,
        prefix: &str,
        on_change: impl Fn(ChangeBatch) + Send + Sync + 'static,
    ) -> Subscription {
        self.subscribe_raw(None, Some((prefix, None)), on_change, None)
    }

    /// Like [`Store::subscribe_under`], with a custom `separator`.
    pub fn subscribe_under_with_separator(
        &self,
        prefix: &str,
        separator: &str,
        on_change: impl Fn(ChangeBatch) + Send + Sync + 'static,
    ) -> Subscription {
        self.subscribe_raw(None, Some((prefix, Some(separator))), on_change, None)
    }

    /// Subscribes to `key` as type `V`, invoking `f` immediately with the current value (unless
    /// suspended or closed) and again after each change.
    pub fn observe<V: ReadValue>(
        &self,
        key: &str,
        f: impl Fn(Option<V>) + Send + Sync + 'static,
    ) -> Subscription {
        let owned_key = key.to_string();
        self.observe_with(key, move |s| s.get::<V>(&owned_key), f)
    }

    /// Subscribes to `key` decoded via `converter`, invoking `f` immediately with the current
    /// value (unless suspended or closed) and again after each change.
    pub fn observe_converted<T, C>(
        &self,
        key: &str,
        converter: C,
        f: impl Fn(std::result::Result<Option<T>, C::Error>) + Send + Sync + 'static,
    ) -> Subscription
    where
        C: Converter<T> + Send + Sync + 'static,
    {
        let owned_key = key.to_string();
        self.observe_with(key, move |s| s.get_converted(&owned_key, &converter), f)
    }

    pub(crate) fn observe_with<T, R, F>(&self, key: &str, read: R, f: F) -> Subscription
    where
        R: Fn(&Store) -> T + Send + Sync + 'static,
        F: Fn(T) + Send + Sync + 'static,
    {
        let read = Arc::new(read);
        let f = Arc::new(f);
        let read_cb = Arc::clone(&read);
        let f_cb = Arc::clone(&f);
        let sub = self.subscribe_key(key, move |batch| {
            let s = batch.store();
            if !s.is_closed() && !s.is_suspended() {
                f_cb(read_cb(s));
            }
        });
        if !self.is_closed() && !self.is_suspended() {
            f(read(self));
        }
        sub
    }

    /// Returns a [`Changes`] iterator (and `Stream` with the `stream` feature) of change batches.
    pub fn changes(&self) -> Changes {
        Changes::new(self.clone())
    }

    /// Returns a [`Values`] iterator/stream following `key` as type `V`.
    pub fn values<V: ReadValue + Send + 'static>(&self, key: &str) -> Values<Option<V>> {
        let owned_key = key.to_string();
        self.values_with(key, move |s| s.get::<V>(&owned_key))
    }

    /// Returns a [`Values`] iterator/stream following `key` decoded via `converter`.
    pub fn values_converted<T, C>(
        &self,
        key: &str,
        converter: C,
    ) -> Values<std::result::Result<Option<T>, C::Error>>
    where
        T: Send + 'static,
        C: Converter<T> + Send + Sync + 'static,
        C::Error: Send + 'static,
    {
        let owned_key = key.to_string();
        self.values_with(key, move |s| s.get_converted(&owned_key, &converter))
    }

    pub(crate) fn values_with<T, R>(&self, key: &str, read: R) -> Values<T>
    where
        T: Send + 'static,
        R: Fn(&Store) -> T + Send + Sync + 'static,
    {
        Values::new(self, key, read)
    }

    pub(crate) fn subscribe_with_release(
        &self,
        on_change: impl Fn(ChangeBatch) + Send + Sync + 'static,
        on_release: impl FnOnce() + Send + 'static,
    ) -> Subscription {
        self.subscribe_raw(None, None, on_change, Some(Box::new(on_release)))
    }

    pub(crate) fn subscribe_key_with_release(
        &self,
        key: &str,
        on_change: impl Fn(ChangeBatch) + Send + Sync + 'static,
        on_release: impl FnOnce() + Send + 'static,
    ) -> Subscription {
        self.subscribe_raw(Some(key), None, on_change, Some(Box::new(on_release)))
    }

    fn subscribe_raw(
        &self,
        key: Option<&str>,
        under: Option<(&str, Option<&str>)>,
        on_change: impl Fn(ChangeBatch) + Send + Sync + 'static,
        on_release: Option<Box<dyn FnOnce() + Send>>,
    ) -> Subscription {
        let ctx = Box::new(ChangeCallbackContext {
            store: self.clone(),
            callback: Box::new(on_change),
            on_release,
        });
        let raw_ctx = Box::into_raw(ctx).cast::<c_void>();

        let sub_ptr = if let Some(k) = key {
            let Some(c_key) = to_cstring(k) else {
                // Key contains NUL and can never match; drop context cleanly and return inert sub.
                release_context::<ChangeCallbackContext>(raw_ctx);
                return Subscription::new(ptr::null_mut(), Some(Arc::clone(&self.inner)));
            };
            unsafe {
                raw::swiftmmkv_store_subscribe_key(
                    self.as_raw(),
                    c_key.as_ptr(),
                    raw_ctx,
                    change_trampoline,
                    Some(release_context::<ChangeCallbackContext>),
                )
            }
        } else if let Some((prefix, separator)) = under {
            let Some(c_prefix) = to_cstring(prefix) else {
                release_context::<ChangeCallbackContext>(raw_ctx);
                return Subscription::new(ptr::null_mut(), Some(Arc::clone(&self.inner)));
            };
            let c_sep = match separator {
                Some(sep) => match to_cstring(sep) {
                    Some(s) => Some(s),
                    None => {
                        release_context::<ChangeCallbackContext>(raw_ctx);
                        return Subscription::new(ptr::null_mut(), Some(Arc::clone(&self.inner)));
                    }
                },
                None => None,
            };
            let sep_ptr = c_sep.as_ref().map_or(ptr::null(), |s| s.as_ptr());
            unsafe {
                raw::swiftmmkv_store_subscribe_under(
                    self.as_raw(),
                    c_prefix.as_ptr(),
                    sep_ptr,
                    raw_ctx,
                    change_trampoline,
                    Some(release_context::<ChangeCallbackContext>),
                )
            }
        } else {
            unsafe {
                raw::swiftmmkv_store_subscribe(
                    self.as_raw(),
                    raw_ctx,
                    change_trampoline,
                    Some(release_context::<ChangeCallbackContext>),
                )
            }
        };

        Subscription::new(sub_ptr, Some(Arc::clone(&self.inner)))
    }

    /// Checks whether another process or another copy of MMKV changed the store, reloading and
    /// notifying listeners if so.
    pub fn check_for_external_changes(&self) {
        unsafe { raw::swiftmmkv_store_check_for_external_changes(self.as_raw()) };
    }

    // MARK: - Suspension & Closing

    /// Returns whether the store is currently suspended.
    pub fn is_suspended(&self) -> bool {
        unsafe { raw::swiftmmkv_store_is_suspended(self.as_raw()) }
    }

    /// Suspends the store, turning away new operations and waiting for in-flight ones to release
    /// file locks.
    ///
    /// Returns [`Error::Locked`] if called while this thread holds an exclusive lock on the store.
    pub fn suspend(&self) -> Result<()> {
        if is_locked_on_current_thread(&self.inner.identity) {
            return Err(Error::Locked);
        }
        unsafe { raw::swiftmmkv_store_suspend(self.as_raw()) };
        Ok(())
    }

    /// Resumes a suspended store and notifies listeners of an external change.
    pub fn resume(&self) {
        unsafe { raw::swiftmmkv_store_resume(self.as_raw()) };
    }

    /// Returns whether the store has been closed.
    pub fn is_closed(&self) -> bool {
        unsafe { raw::swiftmmkv_store_is_closed(self.as_raw()) }
    }

    /// Explicitly closes the store, releasing its memory and files so it can be removed or
    /// restored over.
    ///
    /// Every handle opened over the same files is closed together. Closing twice is harmless.
    /// Returns [`Error::Locked`] if called while this thread holds an exclusive lock on the store.
    pub fn close(&self) -> Result<()> {
        if is_locked_on_current_thread(&self.inner.identity) {
            return Err(Error::Locked);
        }
        unsafe { raw::swiftmmkv_store_close(self.as_raw()) };
        Ok(())
    }

    // MARK: - Maintenance & Backup

    /// Returns the total size of the store's backing file in bytes.
    pub fn byte_size(&self) -> usize {
        unsafe { raw::swiftmmkv_store_byte_size(self.as_raw()) }
    }

    /// Returns the number of bytes in the store's backing file currently holding live data.
    pub fn used_byte_size(&self) -> usize {
        unsafe { raw::swiftmmkv_store_used_byte_size(self.as_raw()) }
    }

    /// Rewrites the store's file without space left behind by removed and overwritten values.
    pub fn trim(&self) {
        unsafe { raw::swiftmmkv_store_trim(self.as_raw()) };
    }

    /// Releases the store's in-memory cache and file mapping without losing data.
    ///
    /// The next read or write reloads the file automatically.
    pub fn release_memory(&self) {
        unsafe { raw::swiftmmkv_store_release_memory(self.as_raw()) };
    }

    /// Blocks until the store's contents are flushed to disk.
    pub fn sync(&self) {
        unsafe { raw::swiftmmkv_store_sync(self.as_raw()) };
    }

    /// Returns whether the store's file format currently tracks per-key expiries.
    pub fn is_expiry_enabled(&self) -> bool {
        unsafe { raw::swiftmmkv_store_is_expiry_enabled(self.as_raw()) }
    }

    /// Rewrites the store's file without per-key expiries (dropping already-expired keys).
    pub fn disable_expiry(&self) -> Result<()> {
        let status = unsafe { raw::swiftmmkv_store_disable_expiry(self.as_raw()) };
        Error::from_status(status)
    }

    /// Re-encrypts the store with `encryption`, or decrypts it with [`Encryption::None`].
    pub fn rekey(&self, encryption: &Encryption) -> Result<()> {
        let (kind, ptr, len) = encryption.to_raw_parts();
        let status = unsafe { raw::swiftmmkv_store_rekey(self.as_raw(), kind, ptr, len) };
        Error::from_status(status)
    }

    /// Copies the store's files into `backup_dir`, replacing any existing copy there.
    pub fn back_up(&self, backup_dir: impl AsRef<Path>) -> Result<()> {
        let c_backup = path_to_cstring(backup_dir.as_ref())?;
        let status = unsafe { raw::swiftmmkv_store_back_up(self.as_raw(), c_backup.as_ptr()) };
        Error::from_status(status)
    }

    /// Replaces the store's contents with its copy in `backup_dir`.
    ///
    /// Returns `Ok(true)` if a backup copy existed and was restored, or `Ok(false)` if `backup_dir`
    /// held no copy of this store.
    pub fn restore(&self, backup_dir: impl AsRef<Path>) -> Result<bool> {
        let c_backup = path_to_cstring(backup_dir.as_ref())?;
        let mut restored = false;
        let status = unsafe {
            raw::swiftmmkv_store_restore(self.as_raw(), c_backup.as_ptr(), &mut restored)
        };
        Error::from_status(status)?;
        Ok(restored)
    }
}

/// RAII guard holding exclusive access to a [`Store`] on the current OS thread.
///
/// This guard is intentionally `!Send` and `!Sync` so it cannot be moved to another thread or
/// held across `.await` points on a multi-threaded executor.
///
/// ```compile_fail
/// use swiftmmkv::Store;
/// fn assert_send<T: Send>() {}
/// assert_send::<swiftmmkv::ExclusiveGuard<'_>>();
/// ```
pub struct ExclusiveGuard<'a> {
    store: &'a Store,
    unlocked: bool,
    // `*const ()` makes `ExclusiveGuard` neither `Send` nor `Sync`.
    _not_send_sync: PhantomData<*const ()>,
}

impl<'a> ExclusiveGuard<'a> {
    /// Explicitly releases the exclusive lock, returning [`Error::LockThreadMismatch`] if
    /// `swiftmmkv_store_unlock_exclusive` reported that this thread did not hold it.
    pub fn unlock(mut self) -> Result<()> {
        self.unlocked = true;
        decrement_lock_depth(&self.store.inner.identity);
        // SAFETY: `self.store` is valid for `'a`.
        let released = unsafe { raw::swiftmmkv_store_unlock_exclusive(self.store.as_raw()) };
        if !released {
            return Err(Error::LockThreadMismatch);
        }
        Ok(())
    }
}

impl Deref for ExclusiveGuard<'_> {
    type Target = Store;

    fn deref(&self) -> &Self::Target {
        self.store
    }
}

impl Drop for ExclusiveGuard<'_> {
    fn drop(&mut self) {
        if !self.unlocked {
            self.unlocked = true;
            decrement_lock_depth(&self.store.inner.identity);
            // SAFETY: `self.store` is valid for `'a`.
            let released = unsafe { raw::swiftmmkv_store_unlock_exclusive(self.store.as_raw()) };
            if !released && !std::thread::panicking() {
                panic!("{}", Error::LockThreadMismatch);
            }
        }
    }
}

impl fmt::Debug for ExclusiveGuard<'_> {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("ExclusiveGuard")
            .field("store", self.store)
            .finish()
    }
}
