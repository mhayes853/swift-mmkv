import { atom, type WritableAtom } from 'jotai/vanilla';
import { RESET } from 'jotai/vanilla/utils';
import type { KeyValue, MMKVKey, MMKVStore, WriteOptions } from 'mhkv-core';
import { readKey } from 'mhkv-core/keys';
import { reader, revisionAtom, type WithResult } from './observation.js';

type WriteValue<K> = K extends MMKVKey<infer T> ? T | typeof RESET : never;
type Update<K> = WriteValue<K> | ((current: KeyValue<K>) => WriteValue<K>);
type ValueAtom<K, Value> = WritableAtom<Value, [update: Update<K>, options?: WriteOptions], boolean>;

/**
 * Read and write a typed key. A functional update reads the latest value under the
 * store lock. RESET removes the key. Writes return the store's boolean result.
 * Coding errors throw unless a read explicitly requests a result.
 */
export function atomWithMMKV<K extends MMKVKey<any>>(
  key: K,
  store: MMKVStore,
  options?: { errors?: 'throw' },
): ValueAtom<K, KeyValue<K>>;
/** Return a KeyResult for coded reads. Writes and updaters still use decoded values. */
export function atomWithMMKV<K extends MMKVKey<any>>(
  key: K,
  store: MMKVStore,
  options: { errors: 'result' },
): ValueAtom<K, WithResult<K>>;
export function atomWithMMKV(
  key: MMKVKey<any>,
  store: MMKVStore,
  { errors = 'throw' }: { errors?: 'throw' | 'result' } = {},
) {
  const read = reader(errors);
  const revision = revisionAtom(store, (refresh) => store.subscribeKey(key, refresh));

  function write(update: unknown, options?: WriteOptions): boolean {
    const apply = (value: unknown) => value === RESET ? store.remove(key) : store.set(key, value, options);
    if (typeof update !== 'function') return apply(update);
    // Keep the result of remove even when an updater returns RESET.
    const result = store.withExclusiveLock(() => apply(update(readKey(key, store))));
    return result.locked && result.value;
  }

  return atom(
    (get) => {
      get(revision);
      return read(key, store);
    },
    (get, set, update: unknown, options?: WriteOptions) => {
      const before = get(revision);
      const accepted = write(update, options);
      // A mounted atom normally received a synchronous notification already.
      if (accepted && get(revision) === before) set(revision, before + 1);
      return accepted;
    },
  );
}
