import { createMHKV, type MHKVClient } from 'mhkv-core';
import { createReactHooks, type MMKVReactHooks } from 'mhkv-core/react';
import { appGroupDirectory, bindAppStateSuspension, defaultDirectory } from './platform.js';
import { loadReactNativeBackend } from './raw.js';

export * from 'mhkv-core';
export { type MMKVReactHooks, type ValueHookResult } from 'mhkv-core/react';
export { loadReactNativeBackend } from './raw.js';
export {
  appGroupDirectory,
  bindAppStateSuspension,
  defaultDirectory,
  type AppStateLike,
} from './platform.js';

let defaultClient: MHKVClient | null = null;
let defaultHooks: MMKVReactHooks | null = null;

function getClient(): MHKVClient {
  if (defaultClient === null) {
    defaultClient = createMHKV(loadReactNativeBackend(), {
      defaultDirectory,
    });
  }
  return defaultClient;
}

function getHooks(): MMKVReactHooks {
  if (defaultHooks === null) {
    defaultHooks = createReactHooks(getClient());
  }
  return defaultHooks;
}

// Core API bound to the React Native JSI backend
export const open: MHKVClient['open'] = (...args) => getClient().open(...args);
export const openTemporary: MHKVClient['openTemporary'] = (...args) =>
  getClient().openTemporary(...args);
export const createMMKV: MHKVClient['createMMKV'] = (...args) =>
  getClient().createMMKV(...args);
export const existsMMKV: MHKVClient['existsMMKV'] = (...args) =>
  getClient().existsMMKV(...args);
export const deleteMMKV: MHKVClient['deleteMMKV'] = (...args) =>
  getClient().deleteMMKV(...args);
export const directory: MHKVClient['directory'] = (...args) =>
  getClient().directory(...args);
export const log: MHKVClient['log'] = {
  get minimumLevel() {
    return getClient().log.minimumLevel;
  },
  set minimumLevel(level) {
    getClient().log.minimumLevel = level;
  },
  write(...args) {
    getClient().log.write(...args);
  },
  setHandler(handler) {
    getClient().log.setHandler(handler);
  },
};
export const subscribeToIntegrityFailures: MHKVClient['subscribeToIntegrityFailures'] = (
  ...args
) => getClient().subscribeToIntegrityFailures(...args);

// React hooks (react-native-mmkv v4 drop-in + typed Key hook)
export const useMMKV: MMKVReactHooks['useMMKV'] = (...args) => getHooks().useMMKV(...args);
export const useMMKVString: MMKVReactHooks['useMMKVString'] = (...args) =>
  getHooks().useMMKVString(...args);
export const useMMKVNumber: MMKVReactHooks['useMMKVNumber'] = (...args) =>
  getHooks().useMMKVNumber(...args);
export const useMMKVBoolean: MMKVReactHooks['useMMKVBoolean'] = (...args) =>
  getHooks().useMMKVBoolean(...args);
export const useMMKVBuffer: MMKVReactHooks['useMMKVBuffer'] = (...args) =>
  getHooks().useMMKVBuffer(...args);
export const useMMKVObject: MMKVReactHooks['useMMKVObject'] = (...args) =>
  getHooks().useMMKVObject(...args);
export const useMMKVKeys: MMKVReactHooks['useMMKVKeys'] = (...args) =>
  getHooks().useMMKVKeys(...args);
export const useMMKVListener: MMKVReactHooks['useMMKVListener'] = (...args) =>
  getHooks().useMMKVListener(...args);
export const useMMKVKey: MMKVReactHooks['useMMKVKey'] = ((...args: Parameters<MMKVReactHooks['useMMKVKey']>) =>
  (getHooks().useMMKVKey as (...a: unknown[]) => unknown)(...args)) as MMKVReactHooks['useMMKVKey'];
