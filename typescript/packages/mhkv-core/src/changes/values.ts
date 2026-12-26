import { KEY_READ, type KeyResult, type MMKVKey } from '../keys.js';
import type { KeyValue } from '../snapshot.js';
import type { LockResult, MMKVStore } from '../store.js';
import type { ChangeBatch } from './batch.js';
import { createSubscriptionAsyncIterable, type ChangesOptions, type Subscription } from './subscription.js';

/** An unavailable store yields the key's missing value, including its default. */
export function readKey<K extends MMKVKey<any>>(key: K, store?: MMKVStore): KeyValue<K> {
  return store ? key[KEY_READ](store) : key.defaultValue;
}

/** Capture a failed read so later changes can still deliver values. */
export function readKeyResult<K extends MMKVKey<any>>(key: K, store?: MMKVStore): KeyResult<KeyValue<K>> {
  try {
    return { ok: true, value: readKey(key, store) };
  } catch (error) {
    return { ok: false, error };
  }
}

/** Remember only that a read is due. A slow consumer reads the latest state when it asks. */
export function latestValues<T>(
  store: MMKVStore,
  subscribe: (listener: (batch: ChangeBatch) => void) => Subscription,
  read: () => LockResult<T>,
  options?: ChangesOptions,
): AsyncIterable<T> {
  return createSubscriptionAsyncIterable<T>(
    store,
    subscribe,
    () => {
      let dirty = true;
      return {
        onEvent(batch, finish) {
          if (batch.reason === 'closed') finish();
          else dirty = true;
        },
        takePending() {
          if (!dirty || store.isClosed || store.isSuspended) return { has: false };
          dirty = false;
          const result = read();
          return result.locked ? { has: true, value: result.value } : { has: false };
        },
        clearPending() {
          dirty = false;
        },
      };
    },
    options,
  );
}
