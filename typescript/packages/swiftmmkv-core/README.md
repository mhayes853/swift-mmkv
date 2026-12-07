# swiftmmkv-core

Shared, zero-dependency TypeScript core API and raw backend contract for
[swift-mmkv](https://github.com/mhayes853/swift-mmkv).

## Architecture

`swiftmmkv-core` defines:

- `swiftmmkv-core/raw`: the `SwiftMMKVRaw` backend interface mirroring
  [`swiftmmkv.h`](../../../Sources/CSwiftMMKV/include/swiftmmkv.h) one-to-one, plus all C constants
  and ABI version validation (`assertBackendCompatible`).
- `swiftmmkv-core`: the idiomatic TypeScript API (`MMKVStore`, `MMKVDirectory`, `Key`, `Expiry`,
  `MMKVError`, `createSwiftMMKV`), which is also a drop-in superset of `react-native-mmkv` v4.
- `swiftmmkv-core/react`: optional React hooks built on `useSyncExternalStore` (`react` is an
  optional peer dependency).

Concrete backends implement `SwiftMMKVRaw` and re-export the bound API:

- [`node-swiftmmkv`](../node-swiftmmkv) — Node.js, Bun, and Deno (Node-API)
- [`react-native-swiftmmkv`](../react-native-swiftmmkv) — React Native on iOS and Android (C++ JSI)

Shared libraries and application logic can depend solely on `swiftmmkv-core` and accept an
`MMKVStore` or `SwiftMMKVClient` from whichever backend the app uses.

```ts
import { Key, type MMKVStore } from 'swiftmmkv-core';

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
