import { useCallback, useEffect, useMemo, useRef, useSyncExternalStore } from 'react';
import type { MMKVConfiguration, SwiftMMKVClient } from './client.js';
import type { MMKVKey } from './keys.js';
import type { MMKVStore } from './store.js';

export type ValueHookResult<T> = readonly [
  value: T,
  setValue: (value: T | undefined) => void,
];

export interface MMKVReactHooks {
  useMMKV(configuration?: MMKVConfiguration): MMKVStore;
  useMMKVString(key: string, instance?: MMKVStore): ValueHookResult<string | undefined>;
  useMMKVNumber(key: string, instance?: MMKVStore): ValueHookResult<number | undefined>;
  useMMKVBoolean(key: string, instance?: MMKVStore): ValueHookResult<boolean | undefined>;
  useMMKVBuffer(key: string, instance?: MMKVStore): ValueHookResult<ArrayBuffer | undefined>;
  useMMKVObject<T>(key: string, instance?: MMKVStore): ValueHookResult<T | undefined>;
  useMMKVKeys(instance?: MMKVStore): string[];
  useMMKVListener(listener: (key: string) => void, instance?: MMKVStore): void;
  useMMKVKey<T>(key: MMKVKey<T, true, boolean>, instance?: MMKVStore): ValueHookResult<T>;
  useMMKVKey<T>(
    key: MMKVKey<T, false, boolean>,
    instance?: MMKVStore,
  ): ValueHookResult<T | undefined>;
}

/**
 * Creates React hooks backed by `useSyncExternalStore` for a `SwiftMMKVClient`.
 * Compatible with `react-native-mmkv` v4 hooks plus typed-key `useMMKVKey`.
 */
export function createReactHooks(client: SwiftMMKVClient): MMKVReactHooks {
  let defaultStore: MMKVStore | null = null;

  const resolveStore = (instance: MMKVStore | undefined): MMKVStore => {
    if (instance !== undefined) {
      return instance;
    }
    if (defaultStore === null || defaultStore.isClosed) {
      defaultStore = client.createMMKV();
    }
    return defaultStore;
  };

  function useCachedKeyValue<T>(
    store: MMKVStore,
    keyName: string,
    read: () => T,
  ): T {
    const versionRef = useRef(0);
    const cacheRef = useRef<{ store: MMKVStore; keyName: string; version: number; value: T } | null>(
      null,
    );

    const subscribe = useCallback(
      (onStoreChange: () => void) => {
        const sub = store.subscribeKey(keyName, () => {
          versionRef.current += 1;
          onStoreChange();
        });
        return () => sub.cancel();
      },
      [store, keyName],
    );

    const getSnapshot = useCallback((): T => {
      const current = cacheRef.current;
      if (
        current !== null &&
        current.store === store &&
        current.keyName === keyName &&
        current.version === versionRef.current
      ) {
        return current.value;
      }
      const value = read();
      cacheRef.current = { store, keyName, version: versionRef.current, value };
      return value;
    }, [store, keyName, read]);

    return useSyncExternalStore(subscribe, getSnapshot, getSnapshot);
  }

  function useMMKV(configuration?: MMKVConfiguration): MMKVStore {
    const id = configuration?.id;
    const path = configuration?.path;
    const encryptionKey = configuration?.encryptionKey;
    const mode = configuration?.mode;
    const readOnly = configuration?.readOnly;
    return useMemo(
      () =>
        configuration === undefined
          ? resolveStore(undefined)
          : client.createMMKV(configuration),
      // eslint-disable-next-line react-hooks/exhaustive-deps
      [id, path, encryptionKey, mode, readOnly],
    );
  }

  function useMMKVString(key: string, instance?: MMKVStore): ValueHookResult<string | undefined> {
    const store = resolveStore(instance);
    const read = useCallback(() => store.getString(key), [store, key]);
    const value = useCachedKeyValue(store, key, read);
    const setValue = useCallback(
      (next: string | undefined) => {
        if (next === undefined) {
          store.remove(key);
        } else {
          store.setString(key, next);
        }
      },
      [store, key],
    );
    return [value, setValue];
  }

  function useMMKVNumber(key: string, instance?: MMKVStore): ValueHookResult<number | undefined> {
    const store = resolveStore(instance);
    const read = useCallback(() => store.getNumber(key), [store, key]);
    const value = useCachedKeyValue(store, key, read);
    const setValue = useCallback(
      (next: number | undefined) => {
        if (next === undefined) {
          store.remove(key);
        } else {
          store.setDouble(key, next);
        }
      },
      [store, key],
    );
    return [value, setValue];
  }

  function useMMKVBoolean(key: string, instance?: MMKVStore): ValueHookResult<boolean | undefined> {
    const store = resolveStore(instance);
    const read = useCallback(() => store.getBoolean(key), [store, key]);
    const value = useCachedKeyValue(store, key, read);
    const setValue = useCallback(
      (next: boolean | undefined) => {
        if (next === undefined) {
          store.remove(key);
        } else {
          store.setBoolean(key, next);
        }
      },
      [store, key],
    );
    return [value, setValue];
  }

  function useMMKVBuffer(
    key: string,
    instance?: MMKVStore,
  ): ValueHookResult<ArrayBuffer | undefined> {
    const store = resolveStore(instance);
    const read = useCallback(() => store.getBuffer(key), [store, key]);
    const value = useCachedKeyValue(store, key, read);
    const setValue = useCallback(
      (next: ArrayBuffer | undefined) => {
        if (next === undefined) {
          store.remove(key);
        } else {
          store.setBytes(key, next);
        }
      },
      [store, key],
    );
    return [value, setValue];
  }

  function useMMKVObject<T>(key: string, instance?: MMKVStore): ValueHookResult<T | undefined> {
    const store = resolveStore(instance);
    const read = useCallback(() => store.getJSON<T>(key), [store, key]);
    const value = useCachedKeyValue(store, key, read);
    const setValue = useCallback(
      (next: T | undefined) => {
        if (next === undefined) {
          store.remove(key);
        } else {
          store.setJSON(key, next);
        }
      },
      [store, key],
    );
    return [value, setValue];
  }

  function useMMKVKeys(instance?: MMKVStore): string[] {
    const store = resolveStore(instance);
    const versionRef = useRef(0);
    const cacheRef = useRef<{ store: MMKVStore; version: number; keys: string[] } | null>(null);

    const subscribe = useCallback(
      (onStoreChange: () => void) => {
        const sub = store.subscribe(() => {
          versionRef.current += 1;
          onStoreChange();
        });
        return () => sub.cancel();
      },
      [store],
    );

    const getSnapshot = useCallback((): string[] => {
      const current = cacheRef.current;
      if (
        current !== null &&
        current.store === store &&
        current.version === versionRef.current
      ) {
        return current.keys;
      }
      const keys = store.getAllKeys();
      cacheRef.current = { store, version: versionRef.current, keys };
      return keys;
    }, [store]);

    return useSyncExternalStore(subscribe, getSnapshot, getSnapshot);
  }

  function useMMKVListener(listener: (key: string) => void, instance?: MMKVStore): void {
    const store = resolveStore(instance);
    const listenerRef = useRef(listener);
    listenerRef.current = listener;

    useEffect(() => {
      const sub = store.addOnValueChangedListener((key) => {
        listenerRef.current(key);
      });
      return () => sub.cancel();
    }, [store]);
  }

  function useMMKVKey<T>(key: MMKVKey<T, true, boolean>, instance?: MMKVStore): ValueHookResult<T>;
  function useMMKVKey<T>(
    key: MMKVKey<T, false, boolean>,
    instance?: MMKVStore,
  ): ValueHookResult<T | undefined>;
  function useMMKVKey<T>(
    key: MMKVKey<T, boolean, boolean>,
    instance?: MMKVStore,
  ): ValueHookResult<T | undefined> {
    const store = resolveStore(instance);
    const read = useCallback(() => store.get(key as MMKVKey<T, false, boolean>), [store, key]);
    const value = useCachedKeyValue(store, key.name, read);
    const setValue = useCallback(
      (next: T | undefined) => {
        if (next === undefined) {
          store.remove(key.name);
        } else {
          store.set(key, next);
        }
      },
      [store, key],
    );
    return [value, setValue];
  }

  return {
    useMMKV,
    useMMKVString,
    useMMKVNumber,
    useMMKVBoolean,
    useMMKVBuffer,
    useMMKVObject,
    useMMKVKeys,
    useMMKVListener,
    useMMKVKey,
  };
}
