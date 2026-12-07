import {
  decodeJsonString,
  KEY_READ,
  type JsonKeyOptions,
  type KeyValueReader,
  type MMKVKey,
  type SchemaJsonKeyOptions,
} from './keys.js';
import type { RawChangeBatch } from './raw.js';

export const DISPOSE: typeof Symbol.dispose = (
  typeof Symbol.dispose === 'symbol' ? Symbol.dispose : Symbol.for('Symbol.dispose')
) as typeof Symbol.dispose;

export interface Subscription extends Disposable {
  cancel(): void;
  /** Alias for `cancel()` matching `react-native-mmkv`'s `Listener.remove()`. */
  remove(): void;
  [Symbol.dispose](): void;
}

export interface ChangeBatch extends KeyValueReader {
  readonly keys: readonly string[];
  readonly isExternal: boolean;
  getNumber(key: string): number | undefined;
  getBuffer(key: string): ArrayBuffer | undefined;
  getJSON<T>(key: string, options: SchemaJsonKeyOptions<T>): T | undefined;
  getJSON<T = unknown>(key: string, options?: JsonKeyOptions<T>): T | undefined;
  get<T>(key: MMKVKey<T, true, boolean>): T;
  get<T>(key: MMKVKey<T, false, boolean>): T | undefined;
}

export interface ChangesOptions {
  readonly signal?: AbortSignal;
}

export function createSubscription(onCancel: () => void): Subscription {
  let cancelled = false;
  const cancel = (): void => {
    if (cancelled) return;
    cancelled = true;
    onCancel();
  };
  return { cancel, remove: cancel, [DISPOSE]: cancel };
}

export interface BatchStoreAccess extends KeyValueReader {
  getNumber(key: string): number | undefined;
  getBuffer(key: string): ArrayBuffer | undefined;
}

export function createChangeBatch(
  store: BatchStoreAccess,
  rawBatch: RawChangeBatch,
): ChangeBatch {
  const keys = Object.freeze([...rawBatch.keys]);
  const isExternal = rawBatch.isExternal;
  return {
    keys,
    isExternal,
    getBoolean: (key) => store.getBoolean(key),
    getInt32: (key) => store.getInt32(key),
    getUint32: (key) => store.getUint32(key),
    getInt64: (key) => store.getInt64(key),
    getUint64: (key) => store.getUint64(key),
    getFloat: (key) => store.getFloat(key),
    getDouble: (key) => store.getDouble(key),
    getNumber: (key) => store.getNumber(key),
    getString: (key) => store.getString(key),
    getBytes: (key) => store.getBytes(key),
    getBuffer: (key) => store.getBuffer(key),
    getStrings: (key) => store.getStrings(key),
    getJSON<T>(key: string, options?: SchemaJsonKeyOptions<T> | JsonKeyOptions<T>): T | undefined {
      const raw = store.getString(key);
      return raw === undefined ? undefined : decodeJsonString<T>(raw, options);
    },
    get<T>(key: MMKVKey<T, boolean, boolean>) {
      return key[KEY_READ](store) as T;
    },
  };
}

/** Shared subscription/abort/wake-up driver for both `changes()` and `values()`. */
function createSubscriptionAsyncIterable<T>(
  store: { readonly isClosed: boolean },
  subscribe: (listener: (batch: ChangeBatch) => void) => Subscription,
  createHandlers: () => {
    onEvent(batch: ChangeBatch, finish: () => void): void;
    takePending(): { readonly has: true; readonly value: T } | { readonly has: false };
    clearPending(): void;
  },
  options?: ChangesOptions,
): AsyncIterable<T> {
  return {
    [Symbol.asyncIterator](): AsyncIterator<T> {
      const signal = options?.signal;
      if (signal?.aborted || store.isClosed) {
        const done = () => Promise.resolve({ done: true as const, value: undefined });
        return { next: done, return: done };
      }

      const handlers = createHandlers();
      let done = false;
      let wake: (() => void) | null = null;

      const notifyWaiter = (): void => {
        const fn = wake;
        wake = null;
        fn?.();
      };

      const finish = (): void => {
        if (done) return;
        done = true;
        sub.cancel();
        signal?.removeEventListener('abort', finish);
        notifyWaiter();
      };

      const sub = subscribe((batch) => {
        if (done) return;
        handlers.onEvent(batch, finish);
        notifyWaiter();
      });

      signal?.addEventListener('abort', finish, { once: true });

      return {
        async next(): Promise<IteratorResult<T>> {
          while (true) {
            try {
              const pending = handlers.takePending();
              if (pending.has) {
                return { done: false, value: pending.value };
              }
            } catch (err) {
              finish();
              throw err;
            }
            if (done) return { done: true, value: undefined };
            await new Promise<void>((resolve) => {
              wake = resolve;
            });
          }
        },
        return(): Promise<IteratorResult<T>> {
          handlers.clearPending();
          finish();
          return Promise.resolve({ done: true, value: undefined });
        },
      };
    },
  };
}

/** Coalescing `AsyncIterable<ChangeBatch>` that keeps every changed key without dropping under backpressure. */
export function createChangesAsyncIterable(
  store: BatchStoreAccess & { readonly isClosed: boolean },
  subscribe: (listener: (batch: ChangeBatch) => void) => Subscription,
  options?: ChangesOptions,
): AsyncIterable<ChangeBatch> {
  return createSubscriptionAsyncIterable<ChangeBatch>(
    store,
    subscribe,
    () => {
      let pendingKeys: Set<string> | null = null;
      let pendingExternal = false;
      let hasPending = false;
      return {
        onEvent(batch, finish) {
          if (!pendingKeys) pendingKeys = new Set();
          for (const k of batch.keys) pendingKeys.add(k);
          pendingExternal = pendingExternal || batch.isExternal;
          hasPending = true;
          if (store.isClosed) finish();
        },
        takePending() {
          if (!hasPending) return { has: false };
          const value = createChangeBatch(store, {
            keys: pendingKeys ? [...pendingKeys] : [],
            isExternal: pendingExternal,
          });
          pendingKeys = null;
          pendingExternal = false;
          hasPending = false;
          return { has: true, value };
        },
        clearPending() {
          pendingKeys = null;
          pendingExternal = false;
          hasPending = false;
        },
      };
    },
    options,
  );
}

/** Latest-value `AsyncIterable` for a typed key: yields immediately, then after each change. */
export function createValuesAsyncIterable<T>(
  store: BatchStoreAccess & { readonly isClosed: boolean },
  key: MMKVKey<T, boolean, boolean>,
  subscribeKey: (name: string, listener: (batch: ChangeBatch) => void) => Subscription,
  options?: ChangesOptions,
): AsyncIterable<T> {
  return createSubscriptionAsyncIterable<T>(
    store,
    (listener) => subscribeKey(key.name, listener),
    () => {
      let dirty = true;
      return {
        onEvent(_batch, finish) {
          if (store.isClosed) {
            finish();
            return;
          }
          dirty = true;
        },
        takePending() {
          if (!dirty || store.isClosed) return { has: false };
          dirty = false;
          return { has: true, value: key[KEY_READ](store) as T };
        },
        clearPending() {
          dirty = false;
        },
      };
    },
    options,
  );
}
