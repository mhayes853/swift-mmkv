# TypeScript bindings for mhkv

TypeScript bindings for [mhkv](https://github.com/mhayes853/mhkv), split into a
shared zero-dependency core and pluggable runtime backends:

- [`packages/mhkv-core`](packages/mhkv-core) — shared idiomatic API, raw backend contract (`MHKVRaw`), typed keys, JSON and Standard Schema values, and optional React hooks (`mhkv-core/react`).
- [`packages/node-mhkv`](packages/node-mhkv) — Node.js, Bun, and Deno backend using a Node-API (N-API v8) C bridge over `libmhkv.{so,dylib}` built by [`Scripts/build-c-library.sh`](../Scripts/build-c-library.sh).
- [`packages/react-native-mhkv`](packages/react-native-mhkv) — React Native (iOS & Android) backend using a pure C++ JSI TurboModule linking `MHKVC`, drop-in compatible with `react-native-mmkv` v4.
- [`packages/mhkv-zod`](packages/mhkv-zod), [`packages/mhkv-valibot`](packages/mhkv-valibot) and [`packages/mhkv-effect`](packages/mhkv-effect) — optional: typed keys from Zod, Valibot and Effect schemas, objects stored with a key for each field, and stores as Effect services, on any backend.
- [`packages/mhkv-schema`](packages/mhkv-schema) — what those three share, for writing a package that supports another schema library.
- [`packages/mhkv-jotai`](packages/mhkv-jotai) — optional JSON storage for Jotai, writable typed atoms and consistent multi-key snapshots, with or without React.
- [`e2e/react-native`](e2e/react-native) — dedicated Expo/React Native E2E test app.

All backends reach MMKV solely through [`mhkv.h`](../swift/Sources/CMHKV/include/mhkv.h)
and verify `mhkv_abi_version()` on load.

## Installation & building

```sh
cd typescript
npm install
npm run build
npm test
```

Building `node-mhkv` invokes [`Scripts/build-c-library.sh`](../Scripts/build-c-library.sh)
(requiring Swift 6.3+, a C11 compiler, and `zlib1g-dev` on Linux). Set `MHKV_LIB_DIR` to a
directory holding a prebuilt `libmhkv.{so,dylib}` and `mhkv.h` to build without Swift.

## Quick start

```ts
import { Expiry, Key, Mode, open } from 'node-mhkv';

using store = open({
  directory: '/var/lib/app/mmkv',
  mode: Mode.SINGLE_PROCESS,
});

store.setString('username', 'blob');
store.setDouble('volume', 0.8);
store.setInt64('snowflake', 9007199254740993n);
store.setJSON('settings', { theme: 'dark' }, { expiry: Expiry.after(3600) });

const username = store.getString('username'); // 'blob' | undefined
const volume = store.getDouble('volume') ?? 1;
```

## Core concepts

### Opening & configuration
Pass all configuration as an options object to `open({ directory, mode, ... })` or
`openTemporary(options?)`. There is no global store configuration. `mode` is required on `open()`
(`Mode.SINGLE_PROCESS` or `Mode.MULTI_PROCESS`).

Two options say what a store does while it is otherwise idle:

| Option | Values |
|---|---|
| `externalChanges`: how a multi-process store watches for changes by another process, while it has a listener | `'default'` (notifications between processes that use this library, and polling every 250 ms), `'notifications-only'`, `{ pollingEveryMs: 100, notifications: false }` (`notifications` is `true` if left out), or `'manual'`, which looks only on reads, writes, and `checkForExternalChanges()` |
| `compaction`: when a writable single-process store reclaims the space left by overwritten or removed values | `'on-demand'` (the default: when a write runs out of room), `'opportunistic'` (also after 500 ms idle), or `{ opportunisticAfterMs: 2000 }` |

An interval that is not a finite positive number, or a value that is not one of these, throws
`MMKVError('invalid-argument')`.

### Store lifetime
Call `store.close()` (or use `using store = open(...)` via `Symbol.dispose`) to release the
store's files so they can be removed or restored over. A closed store remains safe to call: reads
return `undefined`, writes return `false`, and status operations throw `MMKVError('store-is-closed')`.
The underlying C handle is freed via `FinalizationRegistry` once the last JS reference is collected.

### Values & writes
Every wire type in `mhkv.h` has explicit getters and setters (`Boolean`, `Int32`, `Uint32`,
`Int64`/`Uint64` as `bigint`, `Float`, `Double`, `String`, `Bytes` as `Uint8Array`, `Strings` as
`string[]`). Missing keys return `undefined`, distinct from `0`, `false`, or `""`. Writes return a
`boolean` and do not throw on store rejection (empty key, read-only, suspended, closed, item size
limit, or invalid expiry).

### Errors
Every non-`MHKV_OK` status becomes an `MMKVError` carrying both `code` (a string literal union
of every status) and `rawStatus` (the C `mhkv_status` integer). That includes `store.sync()`,
which throws when the contents did not reach the disk or the store is suspended or closed. Opening
an encrypted store with another key throws `wrong-encryption-key` and leaves its files alone. A store
that this library has rewritten since it was encrypted holds a check of its key, so a wrong one is
always noticed. One last rewritten by another copy of MMKV, such as `react-native-mmkv`, or by a
version of this library from before the check, has none. Its key is found to be wrong only because the
data does not decode with it, which misses about one wrong key in 1,400 for a small store, so do not
rely on it to check a key that somebody typed. See
[Docs/swift-core-migration.md](../Docs/swift-core-migration.md).

### Typed keys & caller-chosen coding
`Key.string`, `Key.double`, `Key.bytes` and the rest pair a name with the type stored under it, and
optionally a `{ default }`. Two more kinds of key hold types of your own:

```ts
// Stored as JSON. `encode` and `decode` are for a type JSON cannot hold.
const tags = Key.json('tags', {
  encode: (set: Set<string>) => [...set],
  decode: (json) => new Set(json as string[]),
});

// Stored through a plain key, so `store.getDouble('createdAt')` and other languages read it too.
const createdAt = Key.coded(Key.double('createdAt'), {
  encode: (date: Date) => date.getTime(),
  decode: (ms) => new Date(ms),
});
```

`Key.coded` with a name alone stores a string as it is, without JSON's quotes.

`createValueKey(target, { encode, decode })` takes either: a name, which stores JSON, or a plain key.
Use it in a function of your own that makes keys, such as one for the schemas of a library, so that
whoever calls it chooses where the value is stored.

`Key.json(name, { schema })` takes any [Standard Schema](https://standardschema.dev), and has no
dependency on the library it comes from. The schema checks a value as it is read, and before it is
written:

- A schema only reads. When its output is not a valid input, as with one that turns a string into a
  `Date`, the types require an `encode` that turns it back.
- A schema whose input JSON cannot hold, such as a `Date` or a `Map`, does not compile.
- A transform between values of one type, such as `n => n * 100`, passes both checks and is applied
  again on every read. Give an `encode` that undoes it.
- A schema with asynchronous validation always fails, since reads and writes are synchronous.

[`mhkv-zod`](packages/mhkv-zod), [`mhkv-valibot`](packages/mhkv-valibot) and
[`mhkv-effect`](packages/mhkv-effect) make keys from those libraries' own schemas. They also run Zod
codecs and Effect schemas backwards, keep the library's own errors, and store through a plain key.

A key that has a coding throws a `KeyCodingError` when it fails, with the `key`, the `operation`
(`'encode'` or `'decode'`), and what was thrown as its `cause`. A write decodes what it is about to
store, and fails if a read would, or if an integer is out of the range of its type. Nothing is stored
when a write fails. A default is read only when the key is missing, and never in place of a value that
does not decode.

### One object over several keys
`zodFields`, `valibotFields` and `schemaFields` (Effect) store an object with a key for each of its
fields, named by a prefix and the path to the field. It is what `encode(_:intoKeysUnder:)` does in
Swift, and either language reads what the other wrote. The schema gives the names and the types:

```ts
const settings = zodFields('settings', z.object({
  theme: z.enum(['light', 'dark']).optional(),
  fontSize: z.number().default(16),
  sync: z.object({ isEnabled: z.boolean() }),
}));

store.set(settings, { fontSize: 14, sync: { isEnabled: true } });
// settings.fontSize = 14, settings.sync.isEnabled = true
store.get(settings);                              // The whole object, or undefined
store.update(settings.fields.fontSize, (n) => n + 1); // One field, with a key of its own
useMMKVKey(settings.fields.sync.isEnabled);       // Renders again for this field only
```

The object's key works wherever a key does, with `get`, `set`, `update`, `remove`, `contains`,
`subscribeValue`, `subscribeKey`, `values()` and the hooks.

| Field | Stored as |
|---|---|
| string, number, boolean | `String`, `Double`, `Boolean` |
| `bigint` | `Int64` |
| `Uint8Array` | `Bytes` |
| Object | A key for each of its fields |
| Array, record, mixed union, lazy schema | JSON, under one key |

- **Reading and writing** the object happens under one exclusive lock, and listeners are told once. A
  value is encoded and checked before anything is written, so it is stored whole or not at all, unless
  the process is killed part way.
- **A missing value** has no key: writing `undefined`, or `null` to a field that takes `null`, removes
  it. A field that takes both is stored as JSON, which tells them apart.
- **An object with none of its keys** in the store is `undefined`, or the key's `default`. So is an
  object that was stored with every field missing. If some keys are there and a required one is not,
  reading throws a `KeyCodingError`.
- **Other keys under the prefix** are left alone, such as those of a field that the schema no longer
  has. Swift removes them unless it is told otherwise. `store.removeUnder(prefix)` does so here.
- **A rule between fields**, such as a minimum below a maximum, is checked when the object is written,
  and not when one field is. A field written on its own can leave an object that no longer reads.
- **`{ storage: { count: Key.int32 } }`** stores a field in another type, and `{ separator: '/' }`
  joins names with something other than `.`.
- **Swift** reads every number as a `Double` by default. Decode an object that has a `bigint`, or a
  `storage` of integers, with `numbers: .native`.

The three are made with [`mhkv-schema`](packages/mhkv-schema), which can support the schemas of other
libraries.

### Exclusive lock
`store.withExclusiveLock((s) => ...)` holds the OS thread lock for a synchronous callback and
returns `{ locked: true, value }` or `{ locked: false }` if the store is suspended or closed.
Async/Promise-returning callbacks, calling `close()` or `suspend()` inside the block, and thread
mismatches on unlock all throw immediately. `store.update(key, updater)` wraps read-modify-write
in an exclusive lock.

### Changes, subscriptions & expiry
- `store.subscribe`, `store.subscribeKey`, `store.subscribeUnder`, and `store.subscribeValue`
  return a `Subscription` with idempotent `.cancel()` / `.remove()` / `[Symbol.dispose]()`.
- A `ChangeBatch` is one kind of change. Its `kind` tells them apart, and TypeScript narrows on it:

  ```ts
  store.subscribe((batch) => {
    switch (batch.kind) {
      case 'local-keys': return upload(batch.keys); // One operation here.
      case 'external-keys': return refresh(batch.keys); // Another process.
      case 'whole-store': // Any key may read differently, so `keys` is empty.
        return batch.reason === 'closed' ? stopObserving() : reloadEverything();
    }
  });
  ```

  `reason` is `'external-change'` (another process changed keys that could not be identified),
  `'resumed'`, `'restored-from-backup'`, or `'closed'`. `isExternal` says whether another process
  made the change, or may have.
- `batch.hasChangeCandidate(key)` says whether the batch may have changed `key`, and
  `batch.hasChangeCandidatesUnder(prefix, { separator })` whether it may have changed `prefix` or a
  key under it. Both are true for every whole-store batch.
- `store.changes()` is an `AsyncIterable` of batches that misses no key. When the loop falls behind,
  the waiting batches are merged by kind: one of local keys, one of external keys, and one for each
  whole-store reason, in the order the first of each came. A waiting whole-store batch replaces
  waiting external keys, and local keys are always delivered. It ends after the `'closed'` batch.
- `store.values(key)` is an `AsyncIterable` of a key's latest value. A decoding error ends it.
  `store.valueResults(key)` delivers `{ ok: false, error }` on a failed decode and keeps listening.
  Successful reads give `{ ok: true, value }`.
- `store.snapshot(keys)` reads named keys together under one exclusive lock. The result is
  `{ locked: true, value }`, or `{ locked: false }` if the store is closed or suspended.
  `store.snapshots(keys)` gives the initial snapshot and the latest one after a relevant batch.
  Either can throw `KeyCodingError` for a coded key.

  ```ts
  const keys = { theme: Key.string('settings.theme', { default: 'system' }), volume: Key.double('volume') };
  for await (const { theme, volume } of store.snapshots(keys)) {
    apply(theme, volume ?? 0.5);
  }
  ```

  Names in the result come from the selection. A selection can mix plain, coded and per-field keys.
  Write related values together in `withExclusiveLock` to deliver them as one change. A slow reader
  skips to the latest state. Observations resume after suspension, and stop on close, loop exit or
  cancellation with `{ signal }`. See [Effect observations](packages/mhkv-effect#observations) for
  streams, atoms and reactive queries.
- Expiry is always an explicit write option (`{ expiry: Expiry.after(60) }`, `Expiry.at(date)`,
  `Expiry.never()`), never an implicit default.

### Directories, backups, maintenance, logging & integrity failures
- `directory(path)` exposes `containsStore`, `isStoreValid`, `removeStore`, `removeAllStores`,
  `backUpStore`, `backUpAllStores`, `restoreStore`, and `restoreAllStores`.
- `store.byteSize`, `store.usedByteSize`, `store.trim()`, `store.releaseMemory()`, `store.sync()`,
  `store.rekey()`, `store.disableExpiry()`, `store.backUp()`, and `store.restore()`.
- `log.minimumLevel`, `log.setHandler(fn | null)`, and `subscribeToIntegrityFailures(fn)`.

### Threads & callbacks
`MMKVStore` is safe to use across Node `worker_threads` and native RN threads. Change, log, and
integrity callbacks copy C-owned strings synchronously before hopping onto the JS thread via
`napi_threadsafe_function` (Node) or `CallInvoker` (React Native), and contexts remain alive until
the C release function runs.

### Documented `should` departures from `BINDINGS.md`
- **`createMMKV()` drop-in compatibility:** While `open()` strictly requires `directory` and
  `mode`, `createMMKV(config?)` defaults `mode` to `'single-process'` (and `path` to
  `defaultDirectory()` in `react-native-mhkv`), and `MMKVStore` includes `react-native-mmkv`
  v4 aliases (`getNumber`, `getBuffer`, `getAllKeys`, `clearAll`, `size`, `recrypt`,
  `importAllFrom`, `addOnValueChangedListener`) so existing `react-native-mmkv` codebases can drop
  in `react-native-mhkv` by changing only their import path.
