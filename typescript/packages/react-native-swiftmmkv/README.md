# react-native-swiftmmkv

React Native (iOS & Android) bindings for [swift-mmkv](https://github.com/mhayes853/swift-mmkv),
built on [`swiftmmkv-core`](../swiftmmkv-core) and a pure C++ JSI TurboModule linking `SwiftMMKVC`.

It shares the exact same TypeScript API as [`node-swiftmmkv`](../node-swiftmmkv) and serves as a
drop-in replacement for `react-native-mmkv` v4.

## Drop-in usage (`react-native-mmkv` v4 compatible)

```tsx
import { createMMKV, useMMKVString, useMMKVObject } from 'react-native-swiftmmkv';

export const storage = createMMKV();

storage.set('username', 'blob');
storage.set('volume', 0.8);

export function Profile() {
  const [username, setUsername] = useMMKVString('username');
  const [prefs, setPrefs] = useMMKVObject<{ dark: boolean }>('prefs', storage);
  return null;
}
```

## Full `swiftmmkv` API & React Native helpers

```ts
import {
  appGroupDirectory,
  bindAppStateSuspension,
  defaultDirectory,
  Expiry,
  Key,
  Mode,
  open,
} from 'react-native-swiftmmkv';

const store = open({
  directory: appGroupDirectory('group.com.example.app'),
  mode: Mode.MULTI_PROCESS,
  defaultExpiry: Expiry.after(3600),
});

// Suspend multi-process / app-group stores on iOS backgrounding (0xDEAD10CC safety).
const suspension = bindAppStateSuspension([store]);

const counterKey = Key.int64('counter', { default: 0n });
store.update(counterKey, (n) => n + 1n);
```

## Native build requirements

- **React Native 0.76+** with New Architecture (TurboModules + JSI) enabled.
- **iOS 16+**: autolinked via `react-native-swiftmmkv.podspec`, which links `SwiftMMKVC` via
  CocoaPods SwiftPM integration (`spm_dependency`).
- **Android API 28+**: run `android/scripts/build-android-swift.sh <abi>` with the Swift Android
  SDK before running Gradle to build and package `libSwiftMMKVCDynamic.so` and its Swift runtime
  libraries into `android/src/main/jniLibs/<abi>`.
