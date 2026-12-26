# mhkv-core

Shared, zero-dependency TypeScript core API and raw backend contract for
[mhkv](https://github.com/mhayes853/mhkv).

## Architecture

`mhkv-core` defines:

- `mhkv-core/raw`: the `MHKVRaw` backend interface mirroring
  [`mhkv.h`](../../../swift/Sources/CMHKV/include/mhkv.h) one-to-one, plus all C constants
  and ABI version validation (`assertBackendCompatible`).
- `mhkv-core`: the idiomatic TypeScript API (`MMKVStore`, `MMKVDirectory`, `Key`, `Expiry`,
  `MMKVError`, `createMHKV`), which is also a drop-in superset of `react-native-mmkv` v4.
- `mhkv-core/keys`: what a package needs to make a kind of key of its own, such as
  [`mhkv-schema`](../mhkv-schema). An app has no use for it.
- `mhkv-core/react`: optional React hooks built on `useSyncExternalStore` (`react` is an
  optional peer dependency).

Concrete backends implement `MHKVRaw` and re-export the bound API:

- [`node-mhkv`](../node-mhkv) — Node.js, Bun, and Deno (Node-API)
- [`react-native-mhkv`](../react-native-mhkv) — React Native on iOS and Android (C++ JSI)

Shared libraries and application logic can depend solely on `mhkv-core` and accept an
`MMKVStore` or `MHKVClient` from whichever backend the app uses.

```ts
import { Key, type MMKVStore } from 'mhkv-core';

export const themeKey = Key.string('theme', { default: 'system' });

export function toggleTheme(store: MMKVStore): string {
  let next = 'dark';
  store.update(themeKey, (cur) => {
    next = cur === 'dark' ? 'light' : 'dark';
    return next;
  });
  return next;
}
```

## Logging from a TypeScript package

Use the store's backend logger so applications can filter or redirect diagnostics
through the same `log.minimumLevel` and `log.setHandler` they use for native logs.

```ts
store.log.write('warning', 'my-adapter', 'MMKV rejected the write', 'save');
```

The handler receives the package name in `file`, the optional operation in
`functionName`, and `0` in `line`. Without a handler, TypeScript messages go to
`console.info`, `console.warn`, or `console.error` with a package prefix. Changing
the settings through one store affects every store using the same backend.
