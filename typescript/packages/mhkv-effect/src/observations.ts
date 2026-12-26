import { Effect, Option, Result, Stream } from 'effect';
import type { CoreSnapshot, KeyResult, MMKVKey, MMKVStore, SnapshotKeys } from 'mhkv-core';
import { codingError, LockUnavailable, type CodingFailure } from './errors.js';

/** The result of reading a key, including its default or the possibility of no value. */
export type ReadValue<K> = K extends MMKVKey<infer T, infer D>
  ? D extends true ? T : Option.Option<T>
  : never;

/** Each selected key is read just as it would be by EffectStore.get. */
export type Snapshot<K extends SnapshotKeys> = { readonly [P in keyof K]: ReadValue<K[P]> };

/** Decoding can fail only when the selection includes a coded key. */
export type SnapshotFailure<K extends SnapshotKeys> = CodingFailure<K[keyof K]['isCoded']>;

export interface Observations {
  /** A failed decode is a result. A subsequent write can supply a valid value again. */
  valueResults<K extends MMKVKey<any>>(
    key: K,
  ): Stream.Stream<Result.Result<ReadValue<K>, CodingFailure<K['isCoded']>>>;

  /** Read the selected keys together or fail if the store is closed or suspended. */
  snapshot<K extends SnapshotKeys>(
    keys: K,
  ): Effect.Effect<Snapshot<K>, LockUnavailable | SnapshotFailure<K>>;

  /** The initial snapshot and the latest after relevant batches. A decoding failure ends the stream. */
  snapshots<K extends SnapshotKeys>(keys: K): Stream.Stream<Snapshot<K>, SnapshotFailure<K>>;
}

export function present(key: MMKVKey<any>, value: unknown): unknown {
  return key.hasDefault ? value : Option.fromUndefinedOr(value);
}

export function presentResult<K extends MMKVKey<any>>(key: K, result: KeyResult<unknown>) {
  return result.ok
    ? Result.succeed(present(key, result.value) as ReadValue<K>)
    : Result.fail(codingError(result.error) as CodingFailure<K['isCoded']>);
}

function presentSnapshot<K extends SnapshotKeys>(keys: K, values: CoreSnapshot<K>): Snapshot<K> {
  return Object.fromEntries(
    Object.entries(keys).map(([name, key]) => [name, present(key, values[name])]),
  ) as Snapshot<K>;
}

export function observations(store: MMKVStore): Observations {
  return {
    valueResults<K extends MMKVKey<any>>(key: K) {
      return Stream.map(
        Stream.orDie(Stream.fromAsyncIterable(store.valueResults(key), (error) => error)),
        (result) => presentResult(key, result),
      );
    },
    snapshot<K extends SnapshotKeys>(keys: K) {
      const selection = { ...keys };
      const read = Effect.try({
        try: () => store.snapshot(selection),
        catch: (error) => codingError(error) as SnapshotFailure<K>,
      });
      return Effect.flatMap(read, (result) =>
        result.locked
          ? Effect.succeed(presentSnapshot(selection, result.value))
          : Effect.fail(new LockUnavailable({ message: 'The store is closed or suspended' })),
      );
    },
    snapshots<K extends SnapshotKeys>(keys: K) {
      const selection = { ...keys };
      return Stream.map(
        Stream.fromAsyncIterable(store.snapshots(selection), (error) => codingError(error) as SnapshotFailure<K>),
        (values) => presentSnapshot(selection, values),
      );
    },
  };
}
