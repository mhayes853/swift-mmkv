import assert from 'node:assert/strict';
import test from 'node:test';
import {
  createMHKV,
  createValueKey,
  Expiry,
  Key,
  KeyCodingError,
  MMKVError,
  Mode,
  MHKV_ABI_VERSION,
  SchemaValidationError,
  type LogMessage,
  type MMKVKey,
  type MMKVStore,
  type PlainKey,
  type StandardSchemaV1,
  type ChangeBatch,
  type Compaction,
  type ExternalChanges,
  type StoreHandle,
  type SubscriptionHandle,
  type MHKVRaw,
  type ConfigurationHandle,
  type RawChangeBatch,
} from '../src/index.js';
import {
  MHKV_CHANGE_EXTERNAL_KEYS,
  MHKV_CHANGE_LOCAL_KEYS,
  MHKV_CHANGE_WHOLE_STORE,
  MHKV_SYNC_FAILED,
  MHKV_WHOLE_STORE_REASON_CLOSED,
  MHKV_WHOLE_STORE_REASON_EXTERNAL_CHANGE,
  MHKV_WHOLE_STORE_REASON_NONE,
  MHKV_WHOLE_STORE_REASON_RESTORED_FROM_BACKUP,
  MHKV_WHOLE_STORE_REASON_RESUMED,
  MHKV_WRONG_ENCRYPTION_KEY,
} from '../src/raw.js';

/** Minimal mock backend for testing mhkv-core invariants independent of native code. */
function createMockRaw(overrides?: Partial<MHKVRaw>): MHKVRaw {
  const data = new Map<string, unknown>();
  const listeners = new Set<(batch: RawChangeBatch) => void>();
  let closed = false;
  let suspended = false;
  let lockDepth = 0;
  let deferredKeys = new Set<string>();
  let logLevel = 2;

  const notifyWholeStore = (wholeStoreReason: number, isExternal: boolean) => {
    for (const l of [...listeners]) {
      l({ kind: MHKV_CHANGE_WHOLE_STORE, wholeStoreReason, isExternal, keys: [] });
    }
  };

  const notify = (keys: string[]) => {
    if (lockDepth > 0) {
      for (const k of keys) deferredKeys.add(k);
      return;
    }
    const batch: RawChangeBatch = {
      kind: MHKV_CHANGE_LOCAL_KEYS,
      wholeStoreReason: MHKV_WHOLE_STORE_REASON_NONE,
      isExternal: false,
      keys,
    };
    for (const l of [...listeners]) {
      l(batch);
    }
  };

  const mock: MHKVRaw = {
    mhkv_abi_version: () => MHKV_ABI_VERSION,
    mhkv_status_message: (s) => `status-${s}`,
    mhkv_expiry_never: () => 1n,
    mhkv_expiry_after: (sec) => BigInt(Math.max(1, Math.ceil(sec))),
    mhkv_expiry_at: (sec) => BigInt(Math.max(1, Math.ceil(sec))),

    mhkv_external_changes_notifications_only: () => 1n,
    mhkv_external_changes_polling: () => 2n,
    mhkv_external_changes_manual: () => 3n,

    mhkv_configuration_create: () => ({}) as ConfigurationHandle,
    mhkv_configuration_create_temporary: () => ({}) as ConfigurationHandle,
    mhkv_configuration_destroy: () => {},
    mhkv_configuration_set_id: () => {},
    mhkv_configuration_set_directory: () => {},
    mhkv_configuration_directory: () => '/tmp/mock-mmkv',
    mhkv_configuration_set_mode: () => {},
    mhkv_configuration_set_read_only: () => {},
    mhkv_configuration_set_encryption: () => {},
    mhkv_configuration_set_expected_capacity: () => {},
    mhkv_configuration_set_opportunistic_compaction: () => {},
    mhkv_configuration_set_recovery: () => {},
    mhkv_configuration_set_file_protection: () => {},
    mhkv_configuration_set_compare_before_set: () => {},
    mhkv_configuration_set_item_size_limit: () => {},
    mhkv_configuration_set_default_expiry: () => {},
    mhkv_configuration_set_external_changes: () => {},

    mhkv_store_open: () => ({ status: 0, store: {} as StoreHandle }),
    mhkv_store_destroy: () => {},

    mhkv_store_set_bool: (_s, k, v) => {
      if (closed || suspended) return false;
      data.set(k, v);
      notify([k]);
      return true;
    },
    mhkv_store_set_int32: (_s, k, v) => {
      if (closed || suspended) return false;
      data.set(k, v | 0);
      notify([k]);
      return true;
    },
    mhkv_store_set_uint32: (_s, k, v) => {
      if (closed || suspended) return false;
      data.set(k, v >>> 0);
      notify([k]);
      return true;
    },
    mhkv_store_set_int64: (_s, k, v) => {
      if (closed || suspended) return false;
      data.set(k, v);
      notify([k]);
      return true;
    },
    mhkv_store_set_uint64: (_s, k, v) => {
      if (closed || suspended) return false;
      data.set(k, v);
      notify([k]);
      return true;
    },
    mhkv_store_set_float: (_s, k, v) => {
      if (closed || suspended) return false;
      data.set(k, Math.fround(v));
      notify([k]);
      return true;
    },
    mhkv_store_set_double: (_s, k, v) => {
      if (closed || suspended) return false;
      data.set(k, v);
      notify([k]);
      return true;
    },
    mhkv_store_set_string: (_s, k, v) => {
      if (closed || suspended) return false;
      data.set(k, v);
      notify([k]);
      return true;
    },
    mhkv_store_set_bytes: (_s, k, v) => {
      if (closed || suspended) return false;
      data.set(k, new Uint8Array(v));
      notify([k]);
      return true;
    },
    mhkv_store_set_strings: (_s, k, v) => {
      if (closed || suspended) return false;
      data.set(k, [...v]);
      notify([k]);
      return true;
    },

    mhkv_store_get_bool: (_s, k) => (closed || suspended ? undefined : (data.get(k) as boolean | undefined)),
    mhkv_store_get_int32: (_s, k) => (closed || suspended ? undefined : (data.get(k) as number | undefined)),
    mhkv_store_get_uint32: (_s, k) => (closed || suspended ? undefined : (data.get(k) as number | undefined)),
    mhkv_store_get_int64: (_s, k) => (closed || suspended ? undefined : (data.get(k) as bigint | undefined)),
    mhkv_store_get_uint64: (_s, k) => (closed || suspended ? undefined : (data.get(k) as bigint | undefined)),
    mhkv_store_get_float: (_s, k) => (closed || suspended ? undefined : (data.get(k) as number | undefined)),
    mhkv_store_get_double: (_s, k) => (closed || suspended ? undefined : (data.get(k) as number | undefined)),
    mhkv_store_value_size: (_s, k) => {
      if (closed || suspended || !data.has(k)) return undefined;
      const v = data.get(k);
      if (typeof v === 'string') return Buffer.byteLength(v);
      if (v instanceof Uint8Array) return v.byteLength;
      return 0;
    },
    mhkv_store_get_string: (_s, k) => (closed || suspended ? undefined : (data.get(k) as string | undefined)),
    mhkv_store_get_bytes: (_s, k) => {
      if (closed || suspended) return undefined;
      const v = data.get(k) as Uint8Array | undefined;
      return v ? new Uint8Array(v) : undefined;
    },
    mhkv_store_get_strings: (_s, k) => {
      if (closed || suspended) return undefined;
      const v = data.get(k) as string[] | undefined;
      return v ? [...v] : undefined;
    },

    mhkv_store_contains: (_s, k) => !closed && !suspended && data.has(k),
    mhkv_store_count: () => (closed || suspended ? 0 : data.size),
    mhkv_store_keys: () => (closed || suspended ? [] : [...data.keys()]),
    mhkv_store_keys_under: (_s, prefix, sep) => {
      if (closed || suspended) return [];
      const s = sep ?? '.';
      return [...data.keys()].filter((k) => k === prefix || k.startsWith(prefix + s));
    },
    mhkv_store_remove: (_s, k) => {
      if (closed || suspended) return false;
      const existed = data.delete(k);
      if (existed) notify([k]);
      return existed;
    },
    mhkv_store_remove_many: (_s, keys) => {
      if (closed || suspended) return;
      const removed: string[] = [];
      for (const k of keys) {
        if (data.delete(k)) removed.push(k);
      }
      if (removed.length > 0) notify(removed);
    },
    mhkv_store_remove_under: (_s, prefix, sep) => {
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
    mhkv_store_remove_all: () => {
      if (closed || suspended) return;
      const keys = [...data.keys()];
      data.clear();
      if (keys.length > 0) notify(keys);
    },
    mhkv_store_import_all: () => 0,

    mhkv_store_with_exclusive_lock: (s, body) => body(s),
    mhkv_store_lock_exclusive: () => {
      if (closed || suspended) return false;
      lockDepth += 1;
      return true;
    },
    mhkv_store_unlock_exclusive: () => {
      if (lockDepth === 0) return false;
      lockDepth -= 1;
      if (lockDepth === 0 && deferredKeys.size > 0) {
        const keys = [...deferredKeys];
        deferredKeys = new Set();
        notify(keys);
      }
      return true;
    },

    mhkv_change_batch_has_change_candidate: (batch, key) =>
      batch.kind === MHKV_CHANGE_WHOLE_STORE || batch.keys.includes(key),
    mhkv_change_batch_has_change_candidates_under: (batch, prefix, sep) =>
      batch.kind === MHKV_CHANGE_WHOLE_STORE ||
      batch.keys.some((k) => k === prefix || k.startsWith(prefix + (sep ?? '.'))),
    mhkv_subscription_cancel: (sub) => {
      if (sub) {
        listeners.delete(sub as unknown as (batch: RawChangeBatch) => void);
      }
    },
    mhkv_store_subscribe: (_s, onChange) => {
      listeners.add(onChange);
      return onChange as unknown as SubscriptionHandle;
    },
    mhkv_store_subscribe_key: (_s, key, onChange) => {
      const wrapped = (batch: RawChangeBatch) => {
        if (batch.kind === MHKV_CHANGE_WHOLE_STORE) {
          onChange(batch);
        } else if (batch.keys.includes(key)) {
          onChange({ ...batch, keys: [key] });
        }
      };
      listeners.add(wrapped);
      return wrapped as unknown as SubscriptionHandle;
    },
    mhkv_store_subscribe_under: (_s, prefix, sep, onChange) => {
      const s = sep ?? '.';
      const wrapped = (batch: RawChangeBatch) => {
        const matched = batch.keys.filter((k) => k === prefix || k.startsWith(prefix + s));
        if (batch.kind === MHKV_CHANGE_WHOLE_STORE) {
          onChange(batch);
        } else if (matched.length > 0) {
          onChange({ ...batch, keys: matched });
        }
      };
      listeners.add(wrapped);
      return wrapped as unknown as SubscriptionHandle;
    },
    mhkv_store_check_for_external_changes: () => {},

    mhkv_store_is_suspended: () => suspended,
    mhkv_store_suspend: () => {
      suspended = true;
    },
    mhkv_store_resume: () => {
      suspended = false;
      notifyWholeStore(MHKV_WHOLE_STORE_REASON_RESUMED, true);
    },
    mhkv_store_is_closed: () => closed,
    mhkv_store_close: () => {
      if (closed) return;
      closed = true;
      notifyWholeStore(MHKV_WHOLE_STORE_REASON_CLOSED, false);
    },

    mhkv_store_byte_size: () => 4096,
    mhkv_store_used_byte_size: () => 128,
    mhkv_store_trim: () => {},
    mhkv_store_release_memory: () => {},
    mhkv_store_sync: () => 0,
    mhkv_store_is_expiry_enabled: () => false,
    mhkv_store_disable_expiry: () => 0,
    mhkv_store_rekey: () => 0,
    mhkv_store_back_up: () => 0,
    mhkv_store_restore: () => {
      notifyWholeStore(MHKV_WHOLE_STORE_REASON_RESTORED_FROM_BACKUP, false);
      return { status: 0, restored: true };
    },

    mhkv_directory_contains_store: () => false,
    mhkv_directory_is_store_valid: () => false,
    mhkv_directory_remove_store: () => ({ status: 0, removed: false }),
    mhkv_directory_remove_all_stores: () => ({ status: 0, count: 0 }),
    mhkv_directory_back_up_store: () => ({ status: 0, backedUp: false }),
    mhkv_directory_back_up_all_stores: () => ({ status: 0, count: 0 }),
    mhkv_directory_restore_store: () => ({ status: 0, restored: false }),
    mhkv_directory_restore_all_stores: () => ({ status: 0, count: 0 }),

    mhkv_log_minimum_level: () => logLevel,
    mhkv_log_set_minimum_level: (l) => {
      logLevel = l;
    },
    mhkv_log_set_handler: () => {},
    mhkv_subscribe_to_integrity_failures: () => ({}) as SubscriptionHandle,
    ...overrides,
  };

  return mock;
}

test('createMHKV rejects ABI version mismatch', () => {
  const badRaw = createMockRaw({ mhkv_abi_version: () => MHKV_ABI_VERSION + 99 });
  assert.throws(() => createMHKV(badRaw), /ABI version mismatch/);
});

test('TypeScript diagnostics share a backend’s native handler and minimum level', (t) => {
  const setHandler = t.mock.fn<MHKVRaw['mhkv_log_set_handler']>();
  const raw = createMockRaw({ mhkv_log_set_handler: setHandler });
  const { log } = createMHKV(raw);
  using store = createMHKV(raw).openTemporary();
  const messages: LogMessage[] = [];
  log.setHandler((message) => messages.push(message));
  const native = setHandler.mock.calls[0]!.arguments[0]!;
  native({ level: 3, text: 'native', file: 'file', functionName: 'fn', line: 7 });
  store.log.write('info', 'adapter', 'filtered');
  store.log.write('warning', 'adapter', 'rejected', 'save');
  log.minimumLevel = 'none';
  store.log.write('error', 'adapter', 'muted');
  assert.deepEqual(messages, [
    { level: 'error', text: 'native', file: 'file', functionName: 'fn', line: 7 },
    { level: 'warning', text: 'rejected', file: 'adapter', functionName: 'save', line: 0 },
  ]);

  const info = t.mock.method(console, 'info', () => {});
  log.setHandler(null);
  assert.equal(setHandler.mock.calls[1]!.arguments[0], null);
  log.minimumLevel = 'info';
  store.log.write('info', 'adapter', 'visible');
  assert.deepEqual(info.mock.calls[0]?.arguments, ['[adapter] visible']);
});

test('typed keys, JSON convenience keys, Standard Schema, and custom coded keys', () => {
  const client = createMHKV(createMockRaw());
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
  const pairKey = Key.coded(Key.bytes('pair'), {
    encode: ([a, b]: [number, number]) => new Uint8Array([a, b]),
    decode: (bytes) => [bytes[0] ?? 0, bytes[1] ?? 0] as [number, number],
  });
  store.set(pairKey, [7, 42]);
  assert.deepEqual(store.get(pairKey), [7, 42]);
});

/** A schema of two types, which stands in for a library's. */
function schemaOf<Input, Output = Input>(
  validate: (value: unknown) => Output | undefined,
): StandardSchemaV1<Input, Output> {
  return {
    '~standard': {
      version: 1,
      vendor: 'test',
      validate(value) {
        const output = validate(value);
        return output === undefined ? { issues: [{ message: 'not valid' }] } : { value: output };
      },
    },
  };
}

function codingErrorFrom(body: () => unknown): KeyCodingError {
  try {
    body();
  } catch (error) {
    assert.ok(error instanceof KeyCodingError, String(error));
    return error;
  }
  throw new assert.AssertionError({ message: 'expected a KeyCodingError' });
}

test('a schema key turns an invalid value away before it is stored', () => {
  const store = createMHKV(createMockRaw()).openTemporary();
  const count = Key.json('count', {
    schema: schemaOf<number>((v) => (typeof v === 'number' && v >= 0 ? v : undefined)),
  });

  assert.equal(store.set(count, 3), true);
  const encodeError = codingErrorFrom(() => store.set(count, -1));
  assert.equal(encodeError.key, 'count');
  assert.equal(encodeError.operation, 'encode');
  assert.ok(encodeError.cause instanceof SchemaValidationError);
  assert.deepEqual(encodeError.cause.issues, [{ message: 'not valid' }]);
  // JSON has no NaN or Infinity, so the schema is given what a read would find.
  codingErrorFrom(() => store.set(count, Infinity));
  assert.equal(store.get(count), 3);

  // An update that fails gives up the lock and leaves the value.
  codingErrorFrom(() => store.update(count, () => -1));
  assert.equal(store.update(count, (c) => (c ?? 0) + 1), true);
  assert.equal(store.get(count), 4);

  store.setString('count', '-1');
  assert.equal(codingErrorFrom(() => store.get(count)).operation, 'decode');
  store.setString('count', '{');
  assert.ok(codingErrorFrom(() => store.get(count)).cause instanceof SyntaxError);
  assert.equal(codingErrorFrom(() => store.getJSON('count')).key, 'count');
  assert.equal(codingErrorFrom(() => store.setJSON('count', undefined)).operation, 'encode');
});

test('a schema key encodes an output that is not an input', () => {
  const store = createMHKV(createMockRaw()).openTemporary();
  const dateSchema = schemaOf<string, Date>((v) =>
    typeof v === 'string' && !Number.isNaN(Date.parse(v)) ? new Date(v) : undefined,
  );
  const at = Key.json('at', { schema: dateSchema, encode: (date) => date.toISOString() });

  assert.equal(store.set(at, new Date(5)), true);
  assert.equal(store.getString('at'), '"1970-01-01T00:00:00.005Z"');
  assert.deepEqual(store.get(at), new Date(5));

  // @ts-expect-error A Date is not what the schema reads, so `encode` is required.
  Key.json('at', { schema: dateSchema });
  // @ts-expect-error JSON cannot hold what the schema reads.
  Key.json('at', { schema: schemaOf<{ at: Date }>(() => undefined) });
  // @ts-expect-error The default is an output.
  Key.json('at', { schema: dateSchema, encode: (date) => date.toISOString(), default: 'now' });

  // An interface, an optional property and an unknown one are all JSON.
  interface Profile {
    readonly name: string;
    readonly nickname?: string;
    readonly links: readonly Profile[];
    readonly extra?: unknown;
  }
  const profile = Key.json('profile', {
    schema: schemaOf<Profile>((v) => v as Profile),
    default: { name: 'blob', links: [] },
  });
  assert.equal(store.get(profile).name, 'blob');

  const asynchronous: StandardSchemaV1<number> = {
    '~standard': { version: 1, vendor: 'test', validate: async (v) => ({ value: v as number }) },
  };
  const error = codingErrorFrom(() => store.set(Key.json('n', { schema: asynchronous }), 1));
  assert.match(error.message, /asynchronous/);
  assert.equal(store.contains('n'), false);
});

test('Key.json and Key.coded turn other types into ones a store holds', () => {
  const store = createMHKV(createMockRaw()).openTemporary();

  const tags = Key.json('tags', {
    encode: (set: Set<string>) => [...set],
    decode: (json) => new Set(json as string[]),
    default: new Set<string>(),
  });
  assert.equal(store.update(tags, (set) => new Set([...set, 'a'])), true);
  assert.equal(store.getString('tags'), '["a"]');
  assert.deepEqual(store.get(tags), new Set(['a']));

  const createdAt = Key.coded(Key.double('createdAt'), {
    encode: (date: Date) => date.getTime(),
    decode: (ms) => new Date(ms),
  });
  assert.equal(store.set(createdAt, new Date(5)), true);
  assert.equal(store.getDouble('createdAt'), 5);
  assert.deepEqual(store.get(createdAt), new Date(5));

  // A name alone stores a string as it is, without JSON's quotes.
  const url = Key.coded('url', { encode: (u: URL) => u.href, decode: (href) => new URL(href) });
  assert.equal(store.set(url, new URL('https://example.com/')), true);
  assert.equal(store.getString('url'), 'https://example.com/');
  store.setString('url', 'nope');
  assert.equal(codingErrorFrom(() => store.get(url)).operation, 'decode');

  // @ts-expect-error A key with a default would hide a missing value from the coding.
  Key.coded(Key.double('d', { default: 1 }), { encode: (n: number) => n, decode: (n) => n });
});

test('nothing is stored that a coding could not read again', () => {
  const store = createMHKV(createMockRaw()).openTemporary();
  const finite = (value: unknown): number => {
    if (typeof value !== 'number' || !Number.isFinite(value)) throw new RangeError('not finite');
    return value;
  };

  // JSON has no Infinity, so a read would be given `null`.
  const json = Key.json('json', { encode: (n: number) => n, decode: finite });
  const plain = Key.coded(Key.double('plain'), { encode: (n: number) => n, decode: finite });
  for (const key of [json, plain]) {
    assert.equal(store.set(key, 1), true);
    const error = codingErrorFrom(() => store.set(key, Infinity));
    assert.equal(error.key, key.name);
    assert.equal(error.operation, 'encode');
    assert.ok(error.cause instanceof RangeError);
    assert.equal(store.get(key), 1);
  }
});

test('a coded key turns away an integer that its type cannot hold', () => {
  const store = createMHKV(createMockRaw()).openTemporary();
  const check = <T>(plain: PlainKey<T>, held: T, outside: readonly T[]): void => {
    const key = Key.coded<T, T>(plain, { encode: (value) => value, decode: (stored) => stored });
    assert.equal(store.set(key, held), true);
    for (const value of outside) {
      const error = codingErrorFrom(() => store.set(key, value));
      assert.equal(error.key, plain.name);
      assert.ok(error.cause instanceof RangeError);
    }
    assert.equal(store.get(key), held);
  };
  check(Key.int32('i32'), -(2 ** 31), [2 ** 31, 1.5, NaN]);
  check(Key.uint32('u32'), 2 ** 32 - 1, [2 ** 32, -1]);
  check(Key.int64('i64'), -(2n ** 63n), [2n ** 63n]);
  check(Key.uint64('u64'), 2n ** 64n - 1n, [2n ** 64n, -1n]);
});

test('createValueKey stores JSON under a name, and the type of a plain key', () => {
  const store = createMHKV(createMockRaw()).openTemporary();
  const iso = {
    encode: (date: Date) => date.toISOString(),
    decode: (text: string) => new Date(text),
  };
  const json = createValueKey('json', iso);
  const plain = createValueKey(Key.string('plain'), { ...iso, default: new Date(0) });
  json satisfies MMKVKey<Date, false, true>;
  plain satisfies MMKVKey<Date, true, true>;

  assert.equal(store.get(json), undefined);
  assert.deepEqual(store.get(plain), new Date(0));
  store.set(json, new Date(5));
  store.set(plain, new Date(5));
  assert.equal(store.getString('json'), '"1970-01-01T00:00:00.005Z"');
  assert.equal(store.getString('plain'), '1970-01-01T00:00:00.005Z');
  assert.deepEqual(store.get(json), new Date(5));
  assert.deepEqual(store.get(plain), new Date(5));

  // @ts-expect-error A string cannot be stored as a number.
  createValueKey(Key.double('n'), iso);
  // @ts-expect-error JSON does not hold a bigint.
  createValueKey('n', { encode: (n: string) => BigInt(n), decode: (n: bigint) => String(n) });
});

test('withExclusiveLock guards against close, suspend, async callbacks, and unlock mismatch', () => {
  const client = createMHKV(createMockRaw());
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
  const badUnlockClient = createMHKV(
    createMockRaw({ mhkv_store_unlock_exclusive: () => false }),
  );
  const badStore = badUnlockClient.open({ directory: '/tmp/test2', mode: Mode.SINGLE_PROCESS });
  assert.throws(() => badStore.withExclusiveLock(() => 'ok'), /unlock_exclusive returned false/);
});

test('changes() coalesces backpressure and ends on store close', async () => {
  const client = createMHKV(createMockRaw());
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
  assert.deepEqual(closing.value.keys, []);
  assert.equal(closing.value.isExternal, false);

  const ended = await iter.next();
  assert.equal(ended.done, true);
});

/** A store whose changes the test makes up, and the function that reports one. */
function openScripted(isClosed = () => false) {
  let report: ((batch: RawChangeBatch) => void) | undefined;
  const store = createMHKV(
    createMockRaw({
      mhkv_store_is_closed: isClosed,
      mhkv_store_subscribe: (_s, onChange) => {
        report = onChange;
        return {} as SubscriptionHandle;
      },
    }),
  ).open({ directory: '/tmp/test', mode: Mode.MULTI_PROCESS });
  const batch = (kind: number, keys: string[], wholeStoreReason: number, isExternal: boolean) =>
    report!({ kind, keys, wholeStoreReason, isExternal });
  return {
    store,
    local: (...keys: string[]) =>
      batch(MHKV_CHANGE_LOCAL_KEYS, keys, MHKV_WHOLE_STORE_REASON_NONE, false),
    external: (...keys: string[]) =>
      batch(MHKV_CHANGE_EXTERNAL_KEYS, keys, MHKV_WHOLE_STORE_REASON_NONE, true),
    wholeStore: (reason: number) => batch(MHKV_CHANGE_WHOLE_STORE, [], reason, reason <= 1),
  };
}

/** What a batch says changed, as one value to compare. */
const summary = (batch: ChangeBatch): string =>
  batch.kind === 'whole-store'
    ? batch.reason
    : `${batch.isExternal ? 'external' : 'local'}:${batch.keys.join(',')}`;

test('a batch has a kind, a reason, and change candidates', () => {
  const { store, local, external, wholeStore } = openScripted();
  const heard: ChangeBatch[] = [];
  store.subscribe((batch) => heard.push(batch));

  local('user.name', 'other');
  external('user/name');
  const reasons = [
    MHKV_WHOLE_STORE_REASON_EXTERNAL_CHANGE,
    MHKV_WHOLE_STORE_REASON_RESUMED,
    MHKV_WHOLE_STORE_REASON_RESTORED_FROM_BACKUP,
    MHKV_WHOLE_STORE_REASON_CLOSED,
    99, // One that a later version of the library may add.
  ];
  reasons.forEach(wholeStore);

  assert.deepEqual(
    heard.map(({ kind, reason, keys, isExternal }) => ({ kind, reason, keys, isExternal })),
    [
      { kind: 'local-keys', reason: undefined, keys: ['user.name', 'other'], isExternal: false },
      { kind: 'external-keys', reason: undefined, keys: ['user/name'], isExternal: true },
      { kind: 'whole-store', reason: 'external-change', keys: [], isExternal: true },
      { kind: 'whole-store', reason: 'resumed', keys: [], isExternal: true },
      { kind: 'whole-store', reason: 'restored-from-backup', keys: [], isExternal: false },
      { kind: 'whole-store', reason: 'closed', keys: [], isExternal: false },
      { kind: 'whole-store', reason: 'external-change', keys: [], isExternal: true },
    ],
  );

  const [mine, theirs, whole] = heard as [ChangeBatch, ChangeBatch, ChangeBatch];
  assert.equal(mine.hasChangeCandidate('user.name'), true);
  assert.equal(mine.hasChangeCandidate(Key.string('user.name')), true);
  assert.equal(mine.hasChangeCandidate('user'), false);
  assert.equal(mine.hasChangeCandidatesUnder('user'), true);
  assert.equal(mine.hasChangeCandidatesUnder('user', { separator: '/' }), false);
  assert.equal(theirs.hasChangeCandidatesUnder('user', { separator: '/' }), true);
  assert.equal(whole.hasChangeCandidate('anything'), true);
  assert.equal(whole.hasChangeCandidatesUnder('anything'), true);
});

test('changes() merges waiting batches by kind, in the order the first of each came', async () => {
  const { store, local, external, wholeStore } = openScripted();
  const iter = store.changes()[Symbol.asyncIterator]();
  const take = async (count: number) => {
    const batches: string[] = [];
    for (let i = 0; i < count; i++) batches.push(summary((await iter.next()).value));
    return batches;
  };

  external('x');
  local('b', 'a');
  external('y', 'x');
  local('a', 'c');
  assert.deepEqual(await take(2), ['external:x,y', 'local:b,a,c']);

  // A whole-store change replaces the external keys before it and covers those after it. Local
  // keys are always delivered, and each reason waits once.
  external('x');
  local('a');
  wholeStore(MHKV_WHOLE_STORE_REASON_RESUMED);
  external('y');
  wholeStore(MHKV_WHOLE_STORE_REASON_RESTORED_FROM_BACKUP);
  wholeStore(MHKV_WHOLE_STORE_REASON_RESUMED);
  local('b');
  assert.deepEqual(await take(3), ['local:a,b', 'resumed', 'restored-from-backup']);

  // Nothing of what was delivered is left to merge with.
  external('x');
  assert.deepEqual(await take(1), ['external:x']);
  local('a');
  assert.deepEqual(await take(1), ['local:a']);

  // A batch that is taken is no longer merged with, while the others that wait still are.
  local('a');
  external('x');
  assert.deepEqual(await take(1), ['local:a']);
  local('b');
  external('z');
  assert.deepEqual(await take(2), ['external:x,z', 'local:b']);
  await iter.return!();
});

test('changes() delivers all that waits, and the close last, once the store is closed', async () => {
  let closed = false;
  const { store, local, external, wholeStore } = openScripted(() => closed);
  const iter = store.changes()[Symbol.asyncIterator]();

  // Another thread can close the store before a batch it caused earlier is delivered here.
  closed = true;
  local('a');
  external('x');
  wholeStore(MHKV_WHOLE_STORE_REASON_CLOSED);

  assert.equal(summary((await iter.next()).value), 'local:a');
  assert.equal(summary((await iter.next()).value), 'closed');
  assert.equal((await iter.next()).done, true);
});

test('externalChanges and compaction reach the configuration', () => {
  const calls: string[] = [];
  const client = createMHKV(
    createMockRaw({
      mhkv_external_changes_notifications_only: () => 1n,
      mhkv_external_changes_manual: () => 3n,
      mhkv_external_changes_polling: (seconds, notifications) => {
        calls.push(`polling ${seconds} ${notifications}`);
        return 2n;
      },
      mhkv_configuration_set_external_changes: (_c, value) => calls.push(`external ${value}`),
      mhkv_configuration_set_opportunistic_compaction: (_c, seconds) =>
        calls.push(`compact ${seconds}`),
    }),
  );
  const callsFor = (options: { externalChanges?: unknown; compaction?: unknown }): string[] => {
    calls.length = 0;
    client.openTemporary(options as { externalChanges?: ExternalChanges; compaction?: Compaction });
    return [...calls];
  };

  assert.deepEqual(callsFor({}), []);
  assert.deepEqual(callsFor({ externalChanges: 'default' }), ['external 0']);
  assert.deepEqual(callsFor({ externalChanges: 'notifications-only' }), ['external 1']);
  assert.deepEqual(callsFor({ externalChanges: 'manual' }), ['external 3']);
  assert.deepEqual(callsFor({ externalChanges: { pollingEveryMs: 100 } }), [
    'polling 0.1 true',
    'external 2',
  ]);
  assert.deepEqual(callsFor({ externalChanges: { pollingEveryMs: 50, notifications: false } }), [
    'polling 0.05 false',
    'external 2',
  ]);

  assert.deepEqual(callsFor({ compaction: 'on-demand' }), []);
  assert.deepEqual(callsFor({ compaction: 'opportunistic' }), ['compact 0.5']);
  assert.deepEqual(callsFor({ compaction: { opportunisticAfterMs: 20 } }), ['compact 0.02']);

  // What the types rule out is passed on as an interval that fails the open.
  assert.deepEqual(callsFor({ externalChanges: 'sometimes' }), ['polling NaN true', 'external 2']);
  assert.deepEqual(callsFor({ externalChanges: null }), ['polling NaN true', 'external 2']);
  assert.deepEqual(callsFor({ compaction: 'sometimes' }), ['compact NaN']);
  assert.deepEqual(callsFor({ compaction: { opportunisticAfterMs: '20' } }), ['compact NaN']);
});

test('sync() and integrity failures map the statuses and kinds of version 3', () => {
  let status: number = MHKV_SYNC_FAILED;
  const client = createMHKV(
    createMockRaw({
      mhkv_store_sync: () => status,
      mhkv_store_open: () => ({ status: MHKV_WRONG_ENCRYPTION_KEY, store: null }),
      mhkv_subscribe_to_integrity_failures: (onFailure) => {
        for (const kind of [0, 1, 2]) onFailure('id', kind);
        return {} as SubscriptionHandle;
      },
    }),
  );
  assert.throws(
    () => client.open({ directory: '/tmp/test', mode: Mode.SINGLE_PROCESS }),
    (err: unknown) => err instanceof MMKVError && err.code === 'wrong-encryption-key',
  );

  const store = createMHKV(createMockRaw({ mhkv_store_sync: () => status })).open({
    directory: '/tmp/test',
    mode: Mode.SINGLE_PROCESS,
  });
  assert.throws(
    () => store.sync(),
    (err: unknown) => err instanceof MMKVError && err.code === 'sync-failed',
  );
  status = 0;
  store.sync();

  const kinds: string[] = [];
  client.subscribeToIntegrityFailures((f) => kinds.push(f.kind));
  assert.deepEqual(kinds, ['checksum', 'file-length', 'wrong-encryption-key']);
});

test('createMMKV respects backend defaultDirectory and react-native-mmkv surface', () => {
  const clientWithDefault = createMHKV(createMockRaw(), {
    defaultDirectory: () => '/app/files/mmkv',
  });
  const s = clientWithDefault.createMMKV();
  assert.equal(s.id, 'mmkv.default');
  assert.equal(s.directory, '/app/files/mmkv');
  s.set('k', 'v');
  assert.equal(s.getString('k'), 'v');
  assert.deepEqual(s.getAllKeys(), ['k']);

  const clientWithoutDefault = createMHKV(createMockRaw());
  assert.throws(
    () => clientWithoutDefault.createMMKV(),
    (err: unknown) => err instanceof MMKVError && err.code === 'invalid-argument',
  );
});

test('update() accepts literals in what the updater returns, and rejects other types', () => {
  // Compiled and never called, since what matters is which of these the compiler accepts.
  const typesOnly = (store: MMKVStore): void => {
    type Settings = {
      theme: 'light' | 'dark';
      size: 1 | 2;
      tags: string[];
      kinds: ('a' | 'b')[];
      nested: { mode: 'x' | 'y' };
      pair: [number, 'p' | 'q'];
    };
    const settings = Key.json<Settings>('settings');
    const withDefault = Key.json('settings', { default: {} as Settings });
    const theme = Key.json<'light' | 'dark'>('theme', { default: 'light' });
    const name = Key.string('name', { default: '' });

    store.update(withDefault, (s) => ({ ...s, theme: 'dark', size: 2 }));
    store.update(withDefault, (s) => ({ ...s, nested: { ...s.nested, mode: 'y' }, pair: [1, 'p'] }));
    store.update(withDefault, (s) => ({ ...s, tags: [...s.tags, 't'], kinds: [...s.kinds, 'a'] }));
    store.update(settings, (s) => (s ? { ...s, theme: 'dark' } : undefined));
    store.update(theme, (t) => (t === 'dark' ? 'light' : 'dark'));
    store.update(name, () => 'a');

    // @ts-expect-error 'blue' is not a theme.
    store.update(withDefault, (s) => ({ ...s, theme: 'blue' }));
    // @ts-expect-error The other fields are missing.
    store.update(withDefault, () => ({ theme: 'dark' }));
    // @ts-expect-error A number is not a string.
    store.update(name, () => 1);
  };
  const generic = <T>(store: MMKVStore, key: MMKVKey<T, true>, value: T): boolean =>
    store.update(key, () => value);
  assert.equal(typeof typesOnly, 'function');
  assert.equal(typeof generic, 'function');
});

test('a throwing initial listener is detached and never retried as a decode failure', () => {
  using store = createMHKV(createMockRaw()).openTemporary();
  const key = Key.json<number>('count');
  let calls = 0;
  assert.throws(() => store.subscribeValue(key, () => {
    calls++;
    throw new Error('listener failed');
  }), /listener failed/);
  store.set(key, 3);
  assert.equal(calls, 1);
});

test('snapshots select named values under one lock and coalesce pending reads', async () => {
  const store = createMHKV(createMockRaw()).openTemporary();
  const keys = { name: Key.string('user.name'), score: Key.double('score', { default: 0 }) };
  const snapshots = store.snapshots(keys)[Symbol.asyncIterator]();
  assert.deepEqual(await snapshots.next(), { done: false, value: { name: undefined, score: 0 } });
  store.setString('unrelated', 'ignored');
  const pending = snapshots.next();
  store.withExclusiveLock((s) => {
    s.set(keys.name, 'A');
    s.set(keys.score, 1);
  });
  assert.deepEqual((await pending).value, { name: 'A', score: 1 });
  store.set(keys.score, 2);
  store.set(keys.score, 3);
  assert.deepEqual((await snapshots.next()).value, { name: 'A', score: 3 });
  store.suspend();
  assert.deepEqual(store.snapshot(keys), { locked: false });
  const resumed = snapshots.next();
  store.resume();
  assert.deepEqual((await resumed).value, { name: 'A', score: 3 });
  store.close();
  assert.equal((await snapshots.next()).done, true);
  assert.deepEqual(store.snapshot(keys), { locked: false });
});

test('valueResults survives a failed decode, while snapshots throw and release their subscription', async () => {
  const store = createMHKV(createMockRaw()).openTemporary();
  const key = Key.json<number>('count');
  store.setString('count', '{');
  const results = store.valueResults(key)[Symbol.asyncIterator]();
  const failure = (await results.next()).value;
  assert.equal(failure.ok, false);
  assert.ok(failure.error instanceof KeyCodingError);
  const snapshots = store.snapshots({ key })[Symbol.asyncIterator]();
  assert.throws(() => store.snapshot({ key }), KeyCodingError);
  await assert.rejects(snapshots.next(), KeyCodingError);
  store.set(key, 2);
  assert.equal((await snapshots.next()).done, true);
  assert.deepEqual((await results.next()).value, { ok: true, value: 2 });
  store.remove(key);
  assert.deepEqual((await results.next()).value, { ok: true, value: undefined });
  store.close();
  assert.equal((await results.next()).done, true);
});

test('aborting snapshots clears a pending value and wakes a waiting reader', async () => {
  const store = createMHKV(createMockRaw()).openTemporary();
  const controller = new AbortController();
  const source = store.snapshots({ key: Key.string('key') }, { signal: controller.signal });
  const first = source[Symbol.asyncIterator]();
  const second = source[Symbol.asyncIterator]();
  await first.next();
  const waiting = first.next();
  controller.abort();
  assert.equal((await waiting).done, true);
  assert.equal((await second.next()).done, true);
  assert.equal((await source[Symbol.asyncIterator]().next()).done, true);
});
