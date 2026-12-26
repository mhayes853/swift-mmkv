# react-native-mhkv E2E

End-to-end Expo / React Native test app exercising [`react-native-mhkv`](../../packages/react-native-mhkv)
on iOS and Android (alongside the Swift↔`react-native-mmkv` interop app in [`E2E/`](../../../E2E)).

## Checks covered

- Drop-in `react-native-mmkv` v4 API (`createMMKV`, `set`, `getString`/`getNumber`/`getBoolean`/`getBuffer`, `getAllKeys`, `addOnValueChangedListener`, `existsMMKV`, `deleteMMKV`)
- All `mhkv.h` primitive types including `bigint` `int64`/`uint64` and `string[]`
- Typed keys, `Key.json` with Standard Schema validation, and atomic `update()`
- Zod, Valibot and Effect schemas as keys, and objects stored with a key for each field
- Jotai JSON storage, locked typed updates and snapshots over JSI
- Effect snapshots, synchronous atoms and Reactivity invalidation from one batch
- `withExclusiveLock()` batching and `close()`-inside-lock safety
- Encryption, `rekey`, expiry, `backUp`, and `restore`
- React hooks (`useMMKVString`, `useMMKVKey`) updating synchronously via `useSyncExternalStore`

## Running

The app and the linked `mhkv-jotai` package use the workspace copy of Jotai so that
both see the same `RESET` symbol.

```sh
cd typescript
npm ci
npm run build
cd e2e/react-native
npm install
npm run ios       # iOS Simulator (macOS + Xcode)
npm run android   # Connected Android device or emulator (requires Swift SDK for Android + NDK)
```
