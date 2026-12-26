import { atom, type Atom } from 'jotai/vanilla';
import type { CoreSnapshot, MMKVStore, SnapshotKeys } from 'mhkv-core';
import { snapshotSource } from 'mhkv-core/keys';
import { reader, revisionAtom, type WithResult } from './observation.js';

/** Read a selection under one lock and subscribe once per mounted Jotai store. */
export function atomWithMMKVSnapshot<K extends SnapshotKeys>(
  keys: K,
  store: MMKVStore,
  options?: { errors?: 'throw' },
): Atom<CoreSnapshot<K>>;
/** Keep a failed decode local to its field by returning a KeyResult for each coded key. */
export function atomWithMMKVSnapshot<K extends SnapshotKeys>(
  keys: K,
  store: MMKVStore,
  options: { errors: 'result' },
): Atom<{ readonly [P in keyof K]: WithResult<K[P]> }>;
export function atomWithMMKVSnapshot(
  keys: SnapshotKeys,
  store: MMKVStore,
  { errors = 'throw' }: { errors?: 'throw' | 'result' } = {},
) {
  const source = snapshotSource(store, keys, reader(errors));
  const revision = revisionAtom(store, source.subscribe);
  return atom((get) => {
    get(revision);
    return source.read();
  });
}
