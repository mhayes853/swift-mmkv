use std::collections::HashSet;
use std::ffi::c_void;
use std::fmt;
use std::ptr;
use std::sync::atomic::{AtomicPtr, Ordering};
use std::sync::{Arc, Condvar, Mutex};
use std::time::Duration;

use swiftmmkv_sys as raw;

use crate::converter::Converter;
use crate::ffi_util::{catch_callback_panic, cstr_to_cow};
use crate::key::ReadableKey;
use crate::store::{Store, StoreInner};
use crate::value::ReadValue;

/// A handle to an active callback registration.
///
/// Dropping a `Subscription` cancels it automatically. Call [`Subscription::cancel`] to cancel
/// early (cancelling more than once is harmless), or [`Subscription::detach`] to keep the
/// subscription active until the store is dropped or closed.
pub struct Subscription {
    raw: AtomicPtr<raw::swiftmmkv_subscription>,
    owner: Option<Arc<StoreInner>>,
}

// SAFETY: `swiftmmkv_subscription_cancel` may be called from any thread, and `raw` is accessed
// atomically via `swap` so cancellation happens at most once.
unsafe impl Send for Subscription {}
unsafe impl Sync for Subscription {}

impl Subscription {
    pub(crate) fn new(
        ptr: *mut raw::swiftmmkv_subscription,
        owner: Option<Arc<StoreInner>>,
    ) -> Self {
        Self {
            raw: AtomicPtr::new(ptr),
            owner,
        }
    }

    /// Cancels the subscription. Calling `cancel` more than once is harmless.
    pub fn cancel(&self) {
        let ptr = self.raw.swap(ptr::null_mut(), Ordering::AcqRel);
        if !ptr.is_null() {
            // SAFETY: `ptr` was returned by a `swiftmmkv_*subscribe*` function and has not been
            // cancelled before.
            unsafe { raw::swiftmmkv_subscription_cancel(ptr) };
        }
    }

    /// Detaches the subscription so dropping this handle does not cancel it.
    ///
    /// For store subscriptions, the handle is retained by the [`Store`] and released when the
    /// last handle to the store is dropped. For process-global subscriptions (such as integrity
    /// failure listeners), the listener remains active for the lifetime of the process.
    pub fn detach(self) {
        let ptr = self.raw.swap(ptr::null_mut(), Ordering::AcqRel);
        if !ptr.is_null() {
            if let Some(owner) = self.owner.as_ref() {
                owner.retain_detached_subscription(ptr);
            }
        }
    }
}

impl Drop for Subscription {
    fn drop(&mut self) {
        self.cancel();
    }
}

impl fmt::Debug for Subscription {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let active = !self.raw.load(Ordering::Acquire).is_null();
        f.debug_struct("Subscription")
            .field("active", &active)
            .finish()
    }
}

/// What one operation changed in a [`Store`].
///
/// All keys are copied out before the C callback returns, so a `ChangeBatch` can be kept,
/// cloned, or sent to another thread freely.
#[derive(Clone)]
pub struct ChangeBatch {
    store: Store,
    keys: Vec<String>,
    is_external: bool,
}

impl ChangeBatch {
    pub(crate) fn new(store: Store, keys: Vec<String>, is_external: bool) -> Self {
        Self {
            store,
            keys,
            is_external,
        }
    }

    /// The keys written or removed in this process by the operation, each at most once.
    pub fn keys(&self) -> &[String] {
        &self.keys
    }

    /// Whether another process or another copy of MMKV in this process changed the store.
    ///
    /// External changes do not identify individual keys, so any key may have changed.
    pub const fn is_external(&self) -> bool {
        self.is_external
    }

    /// Returns a reference to the [`Store`] that produced this batch.
    pub const fn store(&self) -> &Store {
        &self.store
    }

    /// Reads a value from the store by string key.
    pub fn get<V: ReadValue>(&self, key: &str) -> Option<V> {
        self.store.get(key)
    }

    /// Reads a value from the store using a typed key.
    pub fn get_key<K: ReadableKey>(&self, key: &K) -> K::Output {
        self.store.get_key(key)
    }

    /// Reads and decodes a value from the store using a [`Converter`].
    pub fn get_converted<T, C: Converter<T>>(
        &self,
        key: &str,
        converter: &C,
    ) -> Result<Option<T>, C::Error> {
        self.store.get_converted(key, converter)
    }
}

impl fmt::Debug for ChangeBatch {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("ChangeBatch")
            .field("keys", &self.keys)
            .field("is_external", &self.is_external)
            .finish()
    }
}

// Callback trampoline machinery

pub(crate) struct ChangeCallbackContext {
    pub(crate) store: Store,
    pub(crate) callback: Box<dyn Fn(ChangeBatch) + Send + Sync>,
    pub(crate) on_release: Option<Box<dyn FnOnce() + Send>>,
}

impl Drop for ChangeCallbackContext {
    fn drop(&mut self) {
        if let Some(f) = self.on_release.take() {
            f();
        }
    }
}

pub(crate) extern "C" fn change_trampoline(
    context: *mut c_void,
    batch_ptr: *const raw::swiftmmkv_change_batch,
) {
    catch_callback_panic(|| {
        if context.is_null() || batch_ptr.is_null() {
            return;
        }
        // SAFETY: `context` points to a live `ChangeCallbackContext` until `release_context` runs.
        let ctx = unsafe { &*(context as *const ChangeCallbackContext) };
        // SAFETY: `batch_ptr` is valid for the duration of this callback.
        let raw_batch = unsafe { &*batch_ptr };

        let mut keys = Vec::with_capacity(raw_batch.key_count);
        if !raw_batch.keys.is_null() && raw_batch.key_count > 0 {
            // SAFETY: `raw_batch.keys` points to `raw_batch.key_count` NUL-terminated C strings.
            let slice = unsafe { std::slice::from_raw_parts(raw_batch.keys, raw_batch.key_count) };
            for &key_ptr in slice {
                keys.push(unsafe { cstr_to_cow(key_ptr) }.into_owned());
            }
        }

        let batch = ChangeBatch::new(ctx.store.clone(), keys, raw_batch.is_external);
        (ctx.callback)(batch);
    });
}

pub(crate) extern "C" fn release_context<T>(context: *mut c_void) {
    catch_callback_panic(|| {
        if !context.is_null() {
            // SAFETY: `context` was allocated with `Box::into_raw` and MMKV guarantees `release`
            // runs once after no callback invocation can still be running.
            unsafe { drop(Box::from_raw(context.cast::<T>())) };
        }
    });
}

// Coalescing Changes iterator (and optional futures_core::Stream)

struct ChangesState {
    pending_keys: Vec<String>,
    pending_key_set: HashSet<String>,
    pending_external: bool,
    has_pending: bool,
    closed: bool,
    #[cfg(feature = "stream")]
    waker: Option<std::task::Waker>,
}

struct ChangesShared {
    state: Mutex<ChangesState>,
    condvar: Condvar,
}

impl ChangesShared {
    fn new(closed: bool) -> Self {
        Self {
            state: Mutex::new(ChangesState {
                pending_keys: Vec::new(),
                pending_key_set: HashSet::new(),
                pending_external: false,
                has_pending: false,
                closed,
                #[cfg(feature = "stream")]
                waker: None,
            }),
            condvar: Condvar::new(),
        }
    }

    fn push_batch(&self, batch: ChangeBatch) {
        let mut st = self.state.lock().unwrap_or_else(|e| e.into_inner());
        for key in batch.keys {
            if st.pending_key_set.insert(key.clone()) {
                st.pending_keys.push(key);
            }
        }
        st.pending_external |= batch.is_external;
        st.has_pending = true;
        #[cfg(feature = "stream")]
        let waker = st.waker.take();
        drop(st);
        self.condvar.notify_all();
        #[cfg(feature = "stream")]
        if let Some(w) = waker {
            w.wake();
        }
    }

    fn mark_closed(&self) {
        let mut st = self.state.lock().unwrap_or_else(|e| e.into_inner());
        st.closed = true;
        #[cfg(feature = "stream")]
        let waker = st.waker.take();
        drop(st);
        self.condvar.notify_all();
        #[cfg(feature = "stream")]
        if let Some(w) = waker {
            w.wake();
        }
    }

    fn take_pending(st: &mut ChangesState, store: &Store) -> Option<ChangeBatch> {
        if !st.has_pending {
            return None;
        }
        let keys = std::mem::take(&mut st.pending_keys);
        st.pending_key_set.clear();
        let is_external = st.pending_external;
        st.pending_external = false;
        st.has_pending = false;
        Some(ChangeBatch::new(store.clone(), keys, is_external))
    }
}

/// An iterator (and `futures_core::Stream` with the `stream` feature) of [`ChangeBatch`]es.
///
/// If the consumer falls behind, pending batches are coalesced into one batch with each changed
/// key listed once. Iteration ends when the store is closed, and dropping `Changes` cancels its
/// underlying subscription.
pub struct Changes {
    store: Store,
    shared: Arc<ChangesShared>,
    _subscription: Subscription,
}

impl Changes {
    pub(crate) fn new(store: Store) -> Self {
        let already_closed = store.is_closed();
        let shared = Arc::new(ChangesShared::new(already_closed));
        let shared_cb = Arc::clone(&shared);
        let shared_rel = Arc::clone(&shared);
        let sub = store.subscribe_with_release(
            move |batch| shared_cb.push_batch(batch),
            move || shared_rel.mark_closed(),
        );
        Self {
            store,
            shared,
            _subscription: sub,
        }
    }

    /// Returns the next pending batch without blocking, if one is ready.
    pub fn try_next(&mut self) -> Option<ChangeBatch> {
        let mut st = self.shared.state.lock().unwrap_or_else(|e| e.into_inner());
        ChangesShared::take_pending(&mut st, &self.store)
    }

    /// Waits up to `timeout` for the next batch, returning `None` on timeout or store close.
    pub fn recv_timeout(&mut self, timeout: Duration) -> Option<ChangeBatch> {
        let mut st = self.shared.state.lock().unwrap_or_else(|e| e.into_inner());
        loop {
            if let Some(batch) = ChangesShared::take_pending(&mut st, &self.store) {
                return Some(batch);
            }
            if st.closed {
                return None;
            }
            let (guard, result) = self
                .shared
                .condvar
                .wait_timeout(st, timeout)
                .unwrap_or_else(|e| e.into_inner());
            st = guard;
            if result.timed_out() {
                return ChangesShared::take_pending(&mut st, &self.store);
            }
        }
    }
}

impl Iterator for Changes {
    type Item = ChangeBatch;

    fn next(&mut self) -> Option<Self::Item> {
        let mut st = self.shared.state.lock().unwrap_or_else(|e| e.into_inner());
        loop {
            if let Some(batch) = ChangesShared::take_pending(&mut st, &self.store) {
                return Some(batch);
            }
            if st.closed {
                return None;
            }
            st = self
                .shared
                .condvar
                .wait(st)
                .unwrap_or_else(|e| e.into_inner());
        }
    }
}

#[cfg(feature = "stream")]
impl futures_core::Stream for Changes {
    type Item = ChangeBatch;

    fn poll_next(
        self: std::pin::Pin<&mut Self>,
        cx: &mut std::task::Context<'_>,
    ) -> std::task::Poll<Option<Self::Item>> {
        let mut st = self.shared.state.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(batch) = ChangesShared::take_pending(&mut st, &self.store) {
            return std::task::Poll::Ready(Some(batch));
        }
        if st.closed {
            return std::task::Poll::Ready(None);
        }
        st.waker = Some(cx.waker().clone());
        std::task::Poll::Pending
    }
}

// Latest-value Values<T> iterator (and optional futures_core::Stream)

struct ValuesState<T> {
    latest: Option<T>,
    closed: bool,
    #[cfg(feature = "stream")]
    waker: Option<std::task::Waker>,
}

struct ValuesShared<T> {
    state: Mutex<ValuesState<T>>,
    condvar: Condvar,
}

impl<T> ValuesShared<T> {
    fn new(initial: Option<T>, closed: bool) -> Self {
        Self {
            state: Mutex::new(ValuesState {
                latest: initial,
                closed,
                #[cfg(feature = "stream")]
                waker: None,
            }),
            condvar: Condvar::new(),
        }
    }

    fn push(&self, value: T) {
        let mut st = self.state.lock().unwrap_or_else(|e| e.into_inner());
        st.latest = Some(value);
        #[cfg(feature = "stream")]
        let waker = st.waker.take();
        drop(st);
        self.condvar.notify_all();
        #[cfg(feature = "stream")]
        if let Some(w) = waker {
            w.wake();
        }
    }

    fn mark_closed(&self) {
        let mut st = self.state.lock().unwrap_or_else(|e| e.into_inner());
        st.closed = true;
        #[cfg(feature = "stream")]
        let waker = st.waker.take();
        drop(st);
        self.condvar.notify_all();
        #[cfg(feature = "stream")]
        if let Some(w) = waker {
            w.wake();
        }
    }
}

/// An iterator (and `futures_core::Stream` with the `stream` feature) of a key's values.
///
/// Delivers the current value immediately (unless the store is suspended or closed), and then
/// delivers updated values as the key changes. A consumer that falls behind skips to the newest
/// value. Iteration ends when the store is closed, and dropping `Values` cancels its underlying
/// subscription.
pub struct Values<T> {
    shared: Arc<ValuesShared<T>>,
    _subscription: Subscription,
}

impl<T: Send + 'static> Values<T> {
    pub(crate) fn new<R>(store: &Store, key: &str, read: R) -> Self
    where
        R: Fn(&Store) -> T + Send + Sync + 'static,
    {
        let already_closed = store.is_closed();
        let initial = if !already_closed && !store.is_suspended() {
            Some(read(store))
        } else {
            None
        };
        let shared = Arc::new(ValuesShared::new(initial, already_closed));
        let shared_cb = Arc::clone(&shared);
        let shared_rel = Arc::clone(&shared);
        let sub = store.subscribe_key_with_release(
            key,
            move |batch| {
                let s = batch.store();
                if !s.is_closed() && !s.is_suspended() {
                    shared_cb.push(read(s));
                }
            },
            move || shared_rel.mark_closed(),
        );
        Self {
            shared,
            _subscription: sub,
        }
    }

    /// Returns the newest pending value without blocking, if one is ready.
    pub fn try_next(&mut self) -> Option<T> {
        let mut st = self.shared.state.lock().unwrap_or_else(|e| e.into_inner());
        st.latest.take()
    }

    /// Waits up to `timeout` for the next value, returning `None` on timeout or store close.
    pub fn recv_timeout(&mut self, timeout: Duration) -> Option<T> {
        let mut st = self.shared.state.lock().unwrap_or_else(|e| e.into_inner());
        loop {
            if let Some(val) = st.latest.take() {
                return Some(val);
            }
            if st.closed {
                return None;
            }
            let (guard, result) = self
                .shared
                .condvar
                .wait_timeout(st, timeout)
                .unwrap_or_else(|e| e.into_inner());
            st = guard;
            if result.timed_out() {
                return st.latest.take();
            }
        }
    }
}

impl<T> Iterator for Values<T> {
    type Item = T;

    fn next(&mut self) -> Option<Self::Item> {
        let mut st = self.shared.state.lock().unwrap_or_else(|e| e.into_inner());
        loop {
            if let Some(val) = st.latest.take() {
                return Some(val);
            }
            if st.closed {
                return None;
            }
            st = self
                .shared
                .condvar
                .wait(st)
                .unwrap_or_else(|e| e.into_inner());
        }
    }
}

#[cfg(feature = "stream")]
impl<T: Unpin> futures_core::Stream for Values<T> {
    type Item = T;

    fn poll_next(
        self: std::pin::Pin<&mut Self>,
        cx: &mut std::task::Context<'_>,
    ) -> std::task::Poll<Option<Self::Item>> {
        let mut st = self.shared.state.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(val) = st.latest.take() {
            return std::task::Poll::Ready(Some(val));
        }
        if st.closed {
            return std::task::Poll::Ready(None);
        }
        st.waker = Some(cx.waker().clone());
        std::task::Poll::Pending
    }
}
