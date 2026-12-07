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
    if (instance !== undefined) return instance;
    if (defaultStore === null || defaultStore.isClosed) {
      defaultStore = client.createMMKV();
    }
    return defaultStore;
  };

  function useCachedSnapshot<T>(
    store: MMKVStore,
    cacheKey: string | null,
    subscribeToStore: (onStoreChange: () => void) => () => void,
    read: () => T,
  ): T {
    const versionRef = useRef(0);
    const cacheRef = useRef<{ store: MMKVStore; cacheKey: string | null; version: number; value: T } | null>(null);

    const subscribe = useCallback(
      (onStoreChange: () => void) =>
        subscribeToStore(() => {
          versionRef.current += 1;
          onStoreChange();
        }),
      [subscribeToStore],
    );

    const getSnapshot = useCallback((): T => {
      const cur = cacheRef.current;
      if (cur !== null && cur.store === store && cur.cacheKey === cacheKey && cur.version === versionRef.current) {
        return cur.value;
      }
      const value = read();
      cacheRef.current = { store, cacheKey, version: versionRef.current, value };
      return value;
    }, [store, cacheKey, read]);

    return useSyncExternalStore(subscribe, getSnapshot, getSnapshot);
  }

  function useKeyState<T>(
    key: string,
    instance: MMKVStore | undefined,
    readValue: (store: MMKVStore, key: string) => T,
    writeValue: (store: MMKVStore, key: string, value: T) => void,
  ): ValueHookResult<T> {
    const store = resolveStore(instance);
    const subscribeToKey = useCallback(
      (onChange: () => void) => {
        const sub = store.subscribeKey(key, onChange);
        return () => sub.cancel();
      },
      [store, key],
    );
    const read = useCallback(() => readValue(store, key), [store, key, readValue]);
    const value = useCachedSnapshot(store, key, subscribeToKey, read);
    const setValue = useCallback(
      (next: T | undefined) => {
        if (next === undefined) store.remove(key);
        else writeValue(store, key, next);
      },
      [store, key, writeValue],
    );
    return [value, setValue];
  }

  function useMMKV(configuration?: MMKVConfiguration): MMKVStore {
    const id = configuration?.id;
    const path = configuration?.path;
    const encryptionKey = configuration?.encryptionKey;
    const mode = configuration?.mode;
    const readOnly = configuration?.readOnly;
    return useMemo(
      () => (configuration === undefined ? resolveStore(undefined) : client.createMMKV(configuration)),
      // eslint-disable-next-line react-hooks/exhaustive-deps
      [id, path, encryptionKey, mode, readOnly],
    );
  }

  const readString = (s: MMKVStore, k: string) => s.getString(k);
  const writeString = (s: MMKVStore, k: string, v: string | undefined) => { if (v !== undefined) s.setString(k, v); };
  const readNumber = (s: MMKVStore, k: string) => s.getNumber(k);
  const writeNumber = (s: MMKVStore, k: string, v: number | undefined) => { if (v !== undefined) s.setDouble(k, v); };
  const readBool = (s: MMKVStore, k: string) => s.getBoolean(k);
  const writeBool = (s: MMKVStore, k: string, v: boolean | undefined) => { if (v !== undefined) s.setBoolean(k, v); };
  const readBuffer = (s: MMKVStore, k: string) => s.getBuffer(k);
  const writeBuffer = (s: MMKVStore, k: string, v: ArrayBuffer | undefined) => { if (v !== undefined) s.setBytes(k, v); };

  function useMMKVObject<T>(key: string, instance?: MMKVStore): ValueHookResult<T | undefined> {
    const read = useCallback((s: MMKVStore, k: string) => s.getJSON<T>(k), []);
    const write = useCallback((s: MMKVStore, k: string, v: T | undefined) => {
      if (v !== undefined) s.setJSON(k, v);
    }, []);
    return useKeyState(key, instance, read, write);
  }

  function useMMKVKeys(instance?: MMKVStore): string[] {
    const store = resolveStore(instance);
    const subscribeAll = useCallback(
      (onChange: () => void) => {
        const sub = store.subscribe(onChange);
        return () => sub.cancel();
      },
      [store],
    );
    const read = useCallback(() => store.getAllKeys(), [store]);
    return useCachedSnapshot(store, null, subscribeAll, read);
  }

  function useMMKVListener(listener: (key: string) => void, instance?: MMKVStore): void {
    const store = resolveStore(instance);
    const listenerRef = useRef(listener);
    listenerRef.current = listener;

    useEffect(() => {
      const sub = store.addOnValueChangedListener((key) => listenerRef.current(key));
      return () => sub.cancel();
    }, [store]);
  }

  function useMMKVKey<T>(key: MMKVKey<T, true, boolean>, instance?: MMKVStore): ValueHookResult<T>;
  function useMMKVKey<T>(key: MMKVKey<T, false, boolean>, instance?: MMKVStore): ValueHookResult<T | undefined>;
  function useMMKVKey<T>(key: MMKVKey<T, boolean, boolean>, instance?: MMKVStore): ValueHookResult<T | undefined> {
    const read = useCallback((s: MMKVStore) => s.get(key as MMKVKey<T, false, boolean>), [key]);
    const write = useCallback((s: MMKVStore, _k: string, v: T | undefined) => {
      if (v !== undefined) s.set(key, v);
    }, [key]);
    return useKeyState(key.name, instance, read, write);
  }

  return {
    useMMKV,
    useMMKVString: (key, instance) => useKeyState(key, instance, readString, writeString),
    useMMKVNumber: (key, instance) => useKeyState(key, instance, readNumber, writeNumber),
    useMMKVBoolean: (key, instance) => useKeyState(key, instance, readBool, writeBool),
    useMMKVBuffer: (key, instance) => useKeyState(key, instance, readBuffer, writeBuffer),
    useMMKVObject,
    useMMKVKeys,
    useMMKVListener,
    useMMKVKey,
  };
}
