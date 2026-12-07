# react-native-swiftmmkv E2E

End-to-end Expo / React Native test app exercising [`react-native-swiftmmkv`](../../packages/react-native-swiftmmkv)
on iOS and Android (alongside the Swift↔`react-native-mmkv` interop app in [`E2E/`](../../../E2E)).

## Checks covered

- Drop-in `react-native-mmkv` v4 API (`createMMKV`, `set`, `getString`/`getNumber`/`getBoolean`/`getBuffer`, `getAllKeys`, `addOnValueChangedListener`, `existsMMKV`, `deleteMMKV`)
- All `swiftmmkv.h` primitive types including `bigint` `int64`/`uint64` and `string[]`
- Typed keys, `Key.json` with Standard Schema validation, and atomic `update()`
- `withExclusiveLock()` batching and `close()`-inside-lock safety
- Encryption, `rekey`, expiry, `backUp`, and `restore`
- React hooks (`useMMKVString`, `useMMKVKey`) updating synchronously via `useSyncExternalStore`

## Running

```sh
cd typescript/e2e/react-native
npm run ios       # iOS Simulator (macOS + Xcode)
npm run android   # Connected Android device or emulator (requires Swift SDK for Android + NDK)
```
