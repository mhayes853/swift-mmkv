import { assertBackendCompatible, type SwiftMMKVRaw } from 'swiftmmkv-core/raw';
import NativeSwiftMMKV from './NativeSwiftMMKV.js';

export * from 'swiftmmkv-core/raw';

declare global {
  // Installed onto the JSI global object by SwiftMMKVHostObject.cpp.
  // eslint-disable-next-line no-var
  var __SwiftMMKVRaw: SwiftMMKVRaw | undefined;
}

let cachedRaw: SwiftMMKVRaw | null = null;

/**
 * Installs (if needed) and returns the JSI `SwiftMMKVRaw` backend.
 * Verifies ABI compatibility immediately.
 */
export function loadReactNativeBackend(): SwiftMMKVRaw {
  if (cachedRaw !== null) {
    return cachedRaw;
  }
  if (globalThis.__SwiftMMKVRaw === undefined) {
    const installed = NativeSwiftMMKV.install();
    if (!installed || globalThis.__SwiftMMKVRaw === undefined) {
      throw new Error(
        'Failed to install react-native-swiftmmkv JSI bindings. Ensure New Architecture / JSI is enabled and the native module is linked.',
      );
    }
  }
  const raw = globalThis.__SwiftMMKVRaw;
  assertBackendCompatible(raw);
  cachedRaw = raw;
  return raw;
}
