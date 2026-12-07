import { createSwiftMMKV, type SwiftMMKVClient } from 'swiftmmkv-core';
import { loadNodeBackend, type NodeBackendOptions } from './raw.js';

export * from 'swiftmmkv-core';
export { loadNodeBackend, type NodeBackendOptions } from './raw.js';

let defaultClient: SwiftMMKVClient | null = null;

function getDefaultClient(): SwiftMMKVClient {
  if (defaultClient === null) {
    defaultClient = createSwiftMMKV(loadNodeBackend());
  }
  return defaultClient;
}

export const raw: SwiftMMKVClient['raw'] = getDefaultClient().raw;
export const open: SwiftMMKVClient['open'] = (...args) => getDefaultClient().open(...args);
export const openTemporary: SwiftMMKVClient['openTemporary'] = (...args) =>
  getDefaultClient().openTemporary(...args);
export const createMMKV: SwiftMMKVClient['createMMKV'] = (...args) =>
  getDefaultClient().createMMKV(...args);
export const existsMMKV: SwiftMMKVClient['existsMMKV'] = (...args) =>
  getDefaultClient().existsMMKV(...args);
export const deleteMMKV: SwiftMMKVClient['deleteMMKV'] = (...args) =>
  getDefaultClient().deleteMMKV(...args);
export const directory: SwiftMMKVClient['directory'] = (...args) =>
  getDefaultClient().directory(...args);
export const log: SwiftMMKVClient['log'] = getDefaultClient().log;
export const subscribeToIntegrityFailures: SwiftMMKVClient['subscribeToIntegrityFailures'] = (
  ...args
) => getDefaultClient().subscribeToIntegrityFailures(...args);
