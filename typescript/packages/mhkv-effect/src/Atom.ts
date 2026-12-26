import type { Result } from 'effect';
import { Atom } from 'effect/reactivity';
import type { MMKVKey, MMKVStore, SnapshotKeys, Subscription } from 'mhkv-core';
import { readKey, readKeyResult, snapshotSource } from 'mhkv-core/keys';
import type { CodingError } from './errors.js';
import { present, presentResult, type ReadValue } from './observations.js';
import type { EffectStore } from './store.js';

/** A coded key carries its decoding error as data so that a later write can recover. */
export type Observed<K extends MMKVKey<any>> = K extends MMKVKey<any, boolean, infer C>
  ? C extends false ? ReadValue<K> : Result.Result<ReadValue<K>, CodingError>
  : never;

/** A decoding failure affects only the key whose value could not be read. */
export type SnapshotState<K extends SnapshotKeys> = { readonly [P in keyof K]: Observed<K[P]> };

function read(key: MMKVKey<any>, store?: MMKVStore): unknown {
  return key.isCoded
    ? presentResult(key, readKeyResult(key, store))
    : present(key, readKey(key, store));
}

function observe<A>(
  store: MMKVStore,
  current: () => A,
  subscribe: (refresh: () => void) => Subscription,
): Atom.Atom<A> {
  return Atom.readable((get) => {
    if (!store.isClosed) {
      const sub = subscribe(() => get.setSelf(current()));
      get.addFinalizer(() => sub.cancel());
    }
    return current();
  });
}

/** A synchronous, read-only atom that subscribes while mounted in an AtomRegistry. */
export function make<K extends MMKVKey<any>>(source: EffectStore, key: K): Atom.Atom<Observed<K>> {
  const { store } = source;
  return observe(store, () => read(key, store) as Observed<K>, (refresh) => store.subscribeKey(key, refresh));
}

/** Observe a set of keys together. Each update reads them under one exclusive lock. */
export function snapshot<K extends SnapshotKeys>(source: EffectStore, keys: K): Atom.Atom<SnapshotState<K>> {
  const { store } = source;
  const snapshot = snapshotSource(store, keys, read);
  return observe(store, () => snapshot.read() as SnapshotState<K>, snapshot.subscribe);
}
