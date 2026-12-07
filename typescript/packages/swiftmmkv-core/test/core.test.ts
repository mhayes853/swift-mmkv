import assert from 'node:assert/strict';
import test from 'node:test';
import {
  createSwiftMMKV,
  Expiry,
  Key,
  MMKVError,
  Mode,
  SWIFTMMKV_ABI_VERSION,
  type StandardSchemaV1,
  type StoreHandle,
  type SubscriptionHandle,
  type SwiftMMKVRaw,
  type ConfigurationHandle,
  type RawChangeBatch,
} from '../src/index.js';

/** Minimal mock backend for testing swiftmmkv-core invariants independent of native code. */
function createMockRaw(overrides?: Partial<SwiftMMKVRaw>): SwiftMMKVRaw {
  const data = new Map<string, unknown>();
  const listeners = new Set<(batch: RawChangeBatch) => void>();
  let closed = false;
  let suspended = false;
  let lockDepth = 0;
  let deferredKeys = new Set<string>();
  let logLevel = 2;

  const notify = (keys: string[], isExternal = false) => {
    if (lockDepth > 0 && !isExternal) {
      for (const k of keys) deferredKeys.add(k);
      return;
    }
    const batch: RawChangeBatch = { keys, isExternal };
    for (const l of [...listeners]) {
      l(batch);
    }
  };

  const mock: SwiftMMKVRaw = {
    swiftmmkv_abi_version: () => SWIFTMMKV_ABI_VERSION,
    swiftmmkv_status_message: (s) => `status-${s}`,
    swiftmmkv_expiry_never: () => 1n,
    swiftmmkv_expiry_after: (sec) => BigInt(Math.max(1, Math.ceil(sec))),
    swiftmmkv_expiry_at: (sec) => BigInt(Math.max(1, Math.ceil(sec))),

    swiftmmkv_configuration_create: () => ({}) as ConfigurationHandle,
    swiftmmkv_configuration_create_temporary: () => ({}) as ConfigurationHandle,
    swiftmmkv_configuration_destroy: () => {},
    swiftmmkv_configuration_set_id: () => {},
    swiftmmkv_configuration_set_directory: () => {},
    swiftmmkv_configuration_directory: () => '/tmp/mock-mmkv',
    swiftmmkv_configuration_set_mode: () => {},
    swiftmmkv_configuration_set_read_only: () => {},
    swiftmmkv_configuration_set_encryption: () => {},
    swiftmmkv_configuration_set_expected_capacity: () => {},
    swiftmmkv_configuration_set_recovery: () => {},
    swiftmmkv_configuration_set_file_protection: () => {},
    swiftmmkv_configuration_set_compare_before_set: () => {},
    swiftmmkv_configuration_set_item_size_limit: () => {},
    swiftmmkv_configuration_set_default_expiry: () => {},

    swiftmmkv_store_open: () => ({ status: 0, store: {} as StoreHandle }),
    swiftmmkv_store_destroy: () => {},

    swiftmmkv_store_set_bool: (_s, k, v) => {
      if (closed || suspended) return false;
      data.set(k, v);
      notify([k]);
      return true;
    },
    swiftmmkv_store_set_int32: (_s, k, v) => {
      if (closed || suspended) return false;
      data.set(k, v | 0);
      notify([k]);
      return true;
    },
    swiftmmkv_store_set_uint32: (_s, k, v) => {
      if (closed || suspended) return false;
      data.set(k, v >>> 0);
      notify([k]);
      return true;
    },
    swiftmmkv_store_set_int64: (_s, k, v) => {
      if (closed || suspended) return false;
      data.set(k, v);
      notify([k]);
      return true;
    },
    swiftmmkv_store_set_uint64: (_s, k, v) => {
      if (closed || suspended) return false;
      data.set(k, v);
      notify([k]);
      return true;
    },
    swiftmmkv_store_set_float: (_s, k, v) => {
      if (closed || suspended) return false;
      data.set(k, Math.fround(v));
      notify([k]);
      return true;
    },
    swiftmmkv_store_set_double: (_s, k, v) => {
      if (closed || suspended) return false;
      data.set(k, v);
      notify([k]);
      return true;
    },
    swiftmmkv_store_set_string: (_s, k, v) => {
      if (closed || suspended) return false;
      data.set(k, v);
      notify([k]);
      return true;
    },
    swiftmmkv_store_set_bytes: (_s, k, v) => {
      if (closed || suspended) return false;
      data.set(k, new Uint8Array(v));
      notify([k]);
      return true;
    },
    swiftmmkv_store_set_strings: (_s, k, v) => {
      if (closed || suspended) return false;
      data.set(k, [...v]);
      notify([k]);
      return true;
    },

    swiftmmkv_store_get_bool: (_s, k) => (closed || suspended ? undefined : (data.get(k) as boolean | undefined)),
    swiftmmkv_store_get_int32: (_s, k) => (closed || suspended ? undefined : (data.get(k) as number | undefined)),
    swiftmmkv_store_get_uint32: (_s, k) => (closed || suspended ? undefined : (data.get(k) as number | undefined)),
    swiftmmkv_store_get_int64: (_s, k) => (closed || suspended ? undefined : (data.get(k) as bigint | undefined)),
    swiftmmkv_store_get_uint64: (_s, k) => (closed || suspended ? undefined : (data.get(k) as bigint | undefined)),
    swiftmmkv_store_get_float: (_s, k) => (closed || suspended ? undefined : (data.get(k) as number | undefined)),
    swiftmmkv_store_get_double: (_s, k) => (closed || suspended ? undefined : (data.get(k) as number | undefined)),
    swiftmmkv_store_value_size: (_s, k) => {
      if (closed || suspended || !data.has(k)) return undefined;
      const v = data.get(k);
      if (typeof v === 'string') return Buffer.byteLength(v);
      if (v instanceof Uint8Array) return v.byteLength;
      return 0;
    },
    swiftmmkv_store_get_string: (_s, k) => (closed || suspended ? undefined : (data.get(k) as string | undefined)),
    swiftmmkv_store_get_bytes: (_s, k) => {
      if (closed || suspended) return undefined;
      const v = data.get(k) as Uint8Array | undefined;
      return v ? new Uint8Array(v) : undefined;
    },
    swiftmmkv_store_get_strings: (_s, k) => {
      if (closed || suspended) return undefined;
      const v = data.get(k) as string[] | undefined;
      return v ? [...v] : undefined;
    },

    swiftmmkv_store_contains: (_s, k) => !closed && !suspended && data.has(k),
    swiftmmkv_store_count: () => (closed || suspended ? 0 : data.size),
    swiftmmkv_store_keys: () => (closed || suspended ? [] : [...data.keys()]),
    swiftmmkv_store_keys_under: (_s, prefix, sep) => {
      if (closed || suspended) return [];
      const s = sep ?? '.';
      return [...data.keys()].filter((k) => k === prefix || k.startsWith(prefix + s));
    },
    swiftmmkv_store_remove: (_s, k) => {
      if (closed || suspended) return false;
      const existed = data.delete(k);
      if (existed) notify([k]);
      return existed;
    },
    swiftmmkv_store_remove_many: (_s, keys) => {
      if (closed || suspended) return;
      const removed: string[] = [];
      for (const k of keys) {
        if (data.delete(k)) removed.push(k);
      }
      if (removed.length > 0) notify(removed);
    },
    swiftmmkv_store_remove_under: (_s, prefix, sep) => {
      if (closed || suspended) return;
      const s = sep ?? '.';
      const removed: string[] = [];
      for (const k of [...data.keys()]) {
        if (k === prefix || k.startsWith(prefix + s)) {
          data.delete(k);
          removed.push(k);
        }
      }
      if (removed.length > 0) notify(removed);
    },
    swiftmmkv_store_remove_all: () => {
      if (closed || suspended) return;
      const keys = [...data.keys()];
      data.clear();
      if (keys.length > 0) notify(keys);
    },
    swiftmmkv_store_import_all: () => 0,

    swiftmmkv_store_with_exclusive_lock: (s, body) => body(s),
    swiftmmkv_store_lock_exclusive: () => {
      if (closed || suspended) return false;
      lockDepth += 1;
      return true;
    },
    swiftmmkv_store_unlock_exclusive: () => {
      if (lockDepth === 0) return false;
      lockDepth -= 1;
      if (lockDepth === 0 && deferredKeys.size > 0) {
        const keys = [...deferredKeys];
        deferredKeys = new Set();
        notify(keys);
      }
      return true;
    },

    swiftmmkv_subscription_cancel: (sub) => {
      if (sub) {
        listeners.delete(sub as unknown as (batch: RawChangeBatch) => void);
      }
    },
    swiftmmkv_store_subscribe: (_s, onChange) => {
      listeners.add(onChange);
      return onChange as unknown as SubscriptionHandle;
    },
    swiftmmkv_store_subscribe_key: (_s, key, onChange) => {
      const wrapped = (batch: RawChangeBatch) => {
        if (batch.isExternal || batch.keys.includes(key)) {
          onChange({
            keys: batch.keys.includes(key) ? [key] : [],
            isExternal: batch.isExternal,
          });
        }
      };
      listeners.add(wrapped);
      return wrapped as unknown as SubscriptionHandle;
    },
    swiftmmkv_store_subscribe_under: (_s, prefix, sep, onChange) => {
      const s = sep ?? '.';
      const wrapped = (batch: RawChangeBatch) => {
        const matched = batch.keys.filter((k) => k === prefix || k.startsWith(prefix + s));
        if (batch.isExternal || matched.length > 0) {
          onChange({ keys: matched, isExternal: batch.isExternal });
        }
      };
      listeners.add(wrapped);
      return wrapped as unknown as SubscriptionHandle;
    },
    swiftmmkv_store_check_for_external_changes: () => {},

    swiftmmkv_store_is_suspended: () => suspended,
    swiftmmkv_store_suspend: () => {
      suspended = true;
    },
    swiftmmkv_store_resume: () => {
      suspended = false;
      notify([], true);
    },
    swiftmmkv_store_is_closed: () => closed,
    swiftmmkv_store_close: () => {
      if (closed) return;
      closed = true;
      notify([], true);
    },

    swiftmmkv_store_byte_size: () => 4096,
    swiftmmkv_store_used_byte_size: () => 128,
    swiftmmkv_store_trim: () => {},
    swiftmmkv_store_release_memory: () => {},
    swiftmmkv_store_sync: () => {},
    swiftmmkv_store_is_expiry_enabled: () => false,
    swiftmmkv_store_disable_expiry: () => 0,
    swiftmmkv_store_rekey: () => 0,
    swiftmmkv_store_back_up: () => 0,
    swiftmmkv_store_restore: () => ({ status: 0, restored: true }),

    swiftmmkv_directory_contains_store: () => false,
    swiftmmkv_directory_is_store_valid: () => false,
    swiftmmkv_directory_remove_store: () => ({ status: 0, removed: false }),
    swiftmmkv_directory_remove_all_stores: () => ({ status: 0, count: 0 }),
    swiftmmkv_directory_back_up_store: () => ({ status: 0, backedUp: false }),
    swiftmmkv_directory_back_up_all_stores: () => ({ status: 0, count: 0 }),
    swiftmmkv_directory_restore_store: () => ({ status: 0, restored: false }),
    swiftmmkv_directory_restore_all_stores: () => ({ status: 0, count: 0 }),

    swiftmmkv_log_minimum_level: () => logLevel,
    swiftmmkv_log_set_minimum_level: (l) => {
      logLevel = l;
    },
    swiftmmkv_log_set_handler: () => {},
    swiftmmkv_subscribe_to_integrity_failures: () => ({}) as SubscriptionHandle,
    ...overrides,
  };

  return mock;
}

test('createSwiftMMKV rejects ABI version mismatch', () => {
  const badRaw = createMockRaw({ swiftmmkv_abi_version: () => SWIFTMMKV_ABI_VERSION + 99 });
  assert.throws(() => createSwiftMMKV(badRaw), /ABI version mismatch/);
});

test('typed keys, JSON convenience keys, Standard Schema, and custom coded keys', () => {
  const client = createSwiftMMKV(createMockRaw());
  const store = client.open({ directory: '/tmp/test', mode: Mode.SINGLE_PROCESS });

  const nameKey = Key.string('name');
  const volKey = Key.double('volume', { default: 0.5 });
  const bigKey = Key.int64('big', { default: 0n });

  assert.equal(store.get(nameKey), undefined);
  assert.equal(store.get(volKey), 0.5);
  assert.equal(store.get(bigKey), 0n);

  assert.equal(store.set(nameKey, 'blob'), true);
  assert.equal(store.set(volKey, 0.9), true);
  assert.equal(store.set(bigKey, 9007199254740993n), true);

  assert.equal(store.get(nameKey), 'blob');
  assert.equal(store.get(volKey), 0.9);
  assert.equal(store.get(bigKey), 9007199254740993n);

  // Untyped set rejects bigint to avoid int64/uint64 ambiguity.
  assert.throws(() => store.set('bad', 12n as never), TypeError);

  // JSON convenience key with Standard Schema validator.
  type Settings = { fontSize: number; theme: 'light' | 'dark' };
  const settingsSchema: StandardSchemaV1<Settings> = {
    '~standard': {
      version: 1,
      vendor: 'test',
      validate(value) {
        if (
          typeof value === 'object' &&
          value !== null &&
          typeof (value as Settings).fontSize === 'number' &&
          ((value as Settings).theme === 'light' || (value as Settings).theme === 'dark')
        ) {
          return { value: value as Settings };
        }
        return { issues: [{ message: 'expected Settings object' }] };
      },
    },
  };

  const settingsKey = Key.json('settings', {
    schema: settingsSchema,
    default: { fontSize: 14, theme: 'light' },
  });

  assert.deepEqual(store.get(settingsKey), { fontSize: 14, theme: 'light' });
  store.set(settingsKey, { fontSize: 18, theme: 'dark' });
  assert.deepEqual(store.get(settingsKey), { fontSize: 18, theme: 'dark' });

  // Corrupt stored JSON still throws instead of silently returning default.
  store.setString('settings', JSON.stringify({ fontSize: 'bad', theme: 'nope' }));
  assert.throws(() => store.get(settingsKey), /Schema validation failed/);

  // One-off getJSON / setJSON.
  store.setJSON('oneoff', { a: 1, b: [2, 3] }, { expiry: Expiry.after(10) });
  assert.deepEqual(store.getJSON('oneoff'), { a: 1, b: [2, 3] });

  // Custom binary codec.
  const pairKey = Key.coded('pair', {
    storage: 'bytes',
    encode: ([a, b]: [number, number]) => new Uint8Array([a, b]),
    decode: (bytes) => [bytes[0] ?? 0, bytes[1] ?? 0] as [number, number],
  });
  store.set(pairKey, [7, 42]);
  assert.deepEqual(store.get(pairKey), [7, 42]);
});

test('withExclusiveLock guards against close, suspend, async callbacks, and unlock mismatch', () => {
  const client = createSwiftMMKV(createMockRaw());
  const store = client.open({ directory: '/tmp/test', mode: Mode.SINGLE_PROCESS });

  // Forbid close() and suspend() inside lock.
  assert.throws(
    () =>
      store.withExclusiveLock((s) => {
        s.close();
      }),
    (err: unknown) => err instanceof MMKVError && err.code === 'invalid-argument',
  );
  assert.throws(
    () =>
      store.withExclusiveLock((s) => {
        s.suspend();
      }),
    (err: unknown) => err instanceof MMKVError && err.code === 'invalid-argument',
  );

  // Reject Promise returned at runtime.
  assert.throws(
    () => store.withExclusiveLock((async () => 42) as never),
    /must be synchronous/,
  );

  // Suspended/closed store returns { locked: false } and skips body.
  store.suspend();
  let ran = false;
  const suspendedRes = store.withExclusiveLock(() => {
    ran = true;
    return 1;
  });
  assert.deepEqual(suspendedRes, { locked: false });
  assert.equal(ran, false);

  // Unlock returning false after lock succeeded must report an error.
  const badUnlockClient = createSwiftMMKV(
    createMockRaw({ swiftmmkv_store_unlock_exclusive: () => false }),
  );
  const badStore = badUnlockClient.open({ directory: '/tmp/test2', mode: Mode.SINGLE_PROCESS });
  assert.throws(() => badStore.withExclusiveLock(() => 'ok'), /unlock_exclusive returned false/);
});

test('changes() coalesces backpressure and ends on store close', async () => {
  const client = createSwiftMMKV(createMockRaw());
  const store = client.open({ directory: '/tmp/test', mode: Mode.SINGLE_PROCESS });

  const iter = store.changes()[Symbol.asyncIterator]();
  store.setString('a', '1');
  store.setString('b', '2');
  store.setString('a', '3');

  const first = await iter.next();
  assert.equal(first.done, false);
  assert.deepEqual([...first.value.keys].sort(), ['a', 'b']);

  store.close();
  const closing = await iter.next();
  assert.equal(closing.done, false);
  assert.equal(closing.value.isExternal, true);

  const ended = await iter.next();
  assert.equal(ended.done, true);
});

test('createMMKV respects backend defaultDirectory and react-native-mmkv surface', () => {
  const clientWithDefault = createSwiftMMKV(createMockRaw(), {
    defaultDirectory: () => '/app/files/mmkv',
  });
  const s = clientWithDefault.createMMKV();
  assert.equal(s.id, 'mmkv.default');
  assert.equal(s.directory, '/app/files/mmkv');
  s.set('k', 'v');
  assert.equal(s.getString('k'), 'v');
  assert.deepEqual(s.getAllKeys(), ['k']);

  const clientWithoutDefault = createSwiftMMKV(createMockRaw());
  assert.throws(
    () => clientWithoutDefault.createMMKV(),
    (err: unknown) => err instanceof MMKVError && err.code === 'invalid-argument',
  );
});
