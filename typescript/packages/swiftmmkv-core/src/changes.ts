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
    if (cancelled) {
      return;
    }
    cancelled = true;
    onCancel();
  };
  return {
    cancel,
    remove: cancel,
    [DISPOSE]: cancel,
  };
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
      if (raw === undefined) {
        return undefined;
      }
      return decodeJsonString<T>(raw, options);
    },
    get<T>(key: MMKVKey<T, boolean, boolean>) {
      return key[KEY_READ](store) as T;
    },
  };
}

/**
 * Coalescing `AsyncIterable<ChangeBatch>` over a store subscription.
 * If the consumer falls behind, pending batches coalesce into one batch keeping every key once.
 * Ends when the store closes or `signal` aborts.
 */
export function createChangesAsyncIterable(
  store: BatchStoreAccess & { readonly isClosed: boolean },
  subscribe: (listener: (batch: ChangeBatch) => void) => Subscription,
  options?: ChangesOptions,
): AsyncIterable<ChangeBatch> {
  return {
    [Symbol.asyncIterator](): AsyncIterator<ChangeBatch> {
      const signal = options?.signal;
      if (signal?.aborted || store.isClosed) {
        return {
          async next() {
            return { done: true, value: undefined };
          },
          async return() {
            return { done: true, value: undefined };
          },
        };
      }

      let done = false;
      let pendingKeys: Set<string> | null = null;
      let pendingExternal = false;
      let hasPending = false;
      let waiter: ((result: IteratorResult<ChangeBatch>) => void) | null = null;

      const finish = (): void => {
        if (done) {
          return;
        }
        done = true;
        sub.cancel();
        if (signal) {
          signal.removeEventListener('abort', onAbort);
        }
        if (waiter) {
          const resolve = waiter;
          waiter = null;
          resolve({ done: true, value: undefined });
        }
      };

      const onAbort = (): void => {
        finish();
      };

      const sub = subscribe((batch) => {
        if (done) {
          return;
        }
        const closedNow = store.isClosed;
        if (waiter) {
          const resolve = waiter;
          waiter = null;
          resolve({ done: false, value: batch });
          if (closedNow) {
            finish();
          }
          return;
        }
        if (!pendingKeys) {
          pendingKeys = new Set();
        }
        for (const k of batch.keys) {
          pendingKeys.add(k);
        }
        pendingExternal = pendingExternal || batch.isExternal;
        hasPending = true;
        if (closedNow) {
          done = true;
          sub.cancel();
          if (signal) {
            signal.removeEventListener('abort', onAbort);
          }
        }
      });

      if (signal) {
        signal.addEventListener('abort', onAbort, { once: true });
      }

      return {
        next(): Promise<IteratorResult<ChangeBatch>> {
          if (hasPending) {
            const batch = createChangeBatch(store, {
              keys: pendingKeys ? [...pendingKeys] : [],
              isExternal: pendingExternal,
            });
            pendingKeys = null;
            pendingExternal = false;
            hasPending = false;
            return Promise.resolve({ done: false, value: batch });
          }
          if (done) {
            return Promise.resolve({ done: true, value: undefined });
          }
          return new Promise<IteratorResult<ChangeBatch>>((resolve) => {
            waiter = resolve;
          });
        },
        return(): Promise<IteratorResult<ChangeBatch>> {
          hasPending = false;
          pendingKeys = null;
          finish();
          return Promise.resolve({ done: true, value: undefined });
        },
      };
    },
  };
}

/**
 * Latest-value `AsyncIterable` for a typed key.
 * Yields the current value immediately, then after each change to the key.
 * Ends when the store closes, `signal` aborts, or decoding throws.
 */
export function createValuesAsyncIterable<T>(
  store: BatchStoreAccess & { readonly isClosed: boolean },
  key: MMKVKey<T, boolean, boolean>,
  subscribeKey: (name: string, listener: (batch: ChangeBatch) => void) => Subscription,
  options?: ChangesOptions,
): AsyncIterable<T> {
  return {
    [Symbol.asyncIterator](): AsyncIterator<T> {
      const signal = options?.signal;
      if (signal?.aborted || store.isClosed) {
        return {
          async next() {
            return { done: true, value: undefined };
          },
          async return() {
            return { done: true, value: undefined };
          },
        };
      }

      let done = false;
      let dirty = true; // yield initial value right away
      let waiter: (() => void) | null = null;

      const wake = (): void => {
        if (waiter) {
          const resolve = waiter;
          waiter = null;
          resolve();
        }
      };

      const finish = (): void => {
        if (done) {
          return;
        }
        done = true;
        sub.cancel();
        if (signal) {
          signal.removeEventListener('abort', onAbort);
        }
        wake();
      };

      const onAbort = (): void => {
        finish();
      };

      const sub = subscribeKey(key.name, () => {
        if (done) {
          return;
        }
        if (store.isClosed) {
          finish();
          return;
        }
        dirty = true;
        wake();
      });

      if (signal) {
        signal.addEventListener('abort', onAbort, { once: true });
      }

      return {
        async next(): Promise<IteratorResult<T>> {
          while (true) {
            if (dirty) {
              dirty = false;
              if (store.isClosed) {
                finish();
                return { done: true, value: undefined };
              }
              try {
                const value = key[KEY_READ](store) as T;
                return { done: false, value };
              } catch (err) {
                finish();
                throw err;
              }
            }
            if (done) {
              return { done: true, value: undefined };
            }
            await new Promise<void>((resolve) => {
              waiter = resolve;
            });
          }
        },
        async return(): Promise<IteratorResult<T>> {
          dirty = false;
          finish();
          return { done: true, value: undefined };
        },
      };
    },
  };
}
