import { AppState, type AppStateStatus } from 'react-native';
import { MMKVError, type MMKVStore, type Subscription } from 'swiftmmkv-core';
import NativeSwiftMMKV from './NativeSwiftMMKV.js';

const DISPOSE: typeof Symbol.dispose = (
  typeof Symbol.dispose === 'symbol' ? Symbol.dispose : Symbol.for('Symbol.dispose')
) as typeof Symbol.dispose;

/**
 * Returns the platform default MMKV directory (`Documents/mmkv` on iOS, `filesDir/mmkv` on Android),
 * matching `react-native-mmkv`'s default directory and Swift's `MMKVDirectory.reactNative()`.
 */
export function defaultDirectory(): string {
  return NativeSwiftMMKV.defaultDirectory();
}

/**
 * Returns the `mmkv` directory inside an iOS App Group container.
 * Throws `MMKVError` with code `'app-group-container-unavailable'` if the container cannot be reached.
 */
export function appGroupDirectory(identifier: string): string {
  const dir = NativeSwiftMMKV.appGroupDirectory(identifier);
  if (dir === null || dir.length === 0) {
    throw new MMKVError(
      'app-group-container-unavailable',
      `App group container "${identifier}" is unavailable`,
    );
  }
  return dir;
}

export interface AppStateLike {
  addEventListener(
    type: 'change',
    listener: (state: AppStateStatus) => void,
  ): { remove(): void };
}

/**
 * Suspends every store in `stores` when the app enters the `'background'` state and resumes them
 * when it becomes `'active'` again, protecting iOS multi-process/app-group stores from `0xDEAD10CC`.
 */
export function bindAppStateSuspension(
  stores: Iterable<MMKVStore>,
  appState: AppStateLike = AppState,
): Subscription {
  const list = [...stores];
  let suspendedByBinding = false;
  let cancelled = false;

  const nativeSub = appState.addEventListener('change', (nextState) => {
    if (cancelled) return;
    if (nextState === 'background' && !suspendedByBinding) {
      suspendedByBinding = true;
      for (const store of list) {
        if (!store.isClosed) {
          store.suspend();
        }
      }
    } else if (nextState === 'active' && suspendedByBinding) {
      suspendedByBinding = false;
      for (const store of list) {
        if (!store.isClosed) {
          store.resume();
        }
      }
    }
  });

  const cancel = (): void => {
    if (cancelled) return;
    cancelled = true;
    nativeSub.remove();
  };

  return {
    cancel,
    remove: cancel,
    [DISPOSE]: cancel,
  };
}
