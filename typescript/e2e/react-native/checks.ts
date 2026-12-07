import {
  createMMKV,
  defaultDirectory,
  deleteMMKV,
  directory,
  existsMMKV,
  Expiry,
  Key,
  MMKVError,
  Mode,
  open,
  openTemporary,
  type StandardSchemaV1,
} from 'react-native-swiftmmkv';

export type CheckResult = {
  name: string;
  passed: boolean;
  error?: string;
};

function expectEqual<T>(actual: T, expected: T, what: string): void {
  const a = JSON.stringify(actual, (_, v) => (typeof v === 'bigint' ? `${v}n` : v));
  const e = JSON.stringify(expected, (_, v) => (typeof v === 'bigint' ? `${v}n` : v));
  if (a !== e) {
    throw new Error(`${what}: expected ${e}, got ${a}`);
  }
}

function expectThrowsCode(fn: () => void, code: string, what: string): void {
  try {
    fn();
  } catch (err) {
    if (err instanceof MMKVError && err.code === code) {
      return;
    }
    throw new Error(`${what}: expected MMKVError(${code}), got ${String(err)}`);
  }
  throw new Error(`${what}: expected MMKVError(${code}), but did not throw`);
}

const checks: [name: string, run: () => void][] = [
  [
    'Drop-in react-native-mmkv v4 surface works with default directory',
    () => {
      const id = 'rn-e2e.compat';
      const storage = createMMKV({ id });
      storage.clearAll();

      const changed: string[] = [];
      const sub = storage.addOnValueChangedListener((k) => changed.push(k));

      storage.set('str', 'héllo from JSI 👋');
      storage.set('num', 1234.5);
      storage.set('bool', true);
      storage.set('buf', new Uint8Array([0, 1, 2, 254, 255]).buffer);

      expectEqual(storage.getString('str'), 'héllo from JSI 👋', 'string');
      expectEqual(storage.getNumber('num'), 1234.5, 'number');
      expectEqual(storage.getBoolean('bool'), true, 'boolean');
      expectEqual(
        Array.from(new Uint8Array(storage.getBuffer('buf')!)),
        [0, 1, 2, 254, 255],
        'buffer',
      );
      expectEqual(storage.getAllKeys().sort(), ['bool', 'buf', 'num', 'str'], 'keys');
      expectEqual(changed, ['str', 'num', 'bool', 'buf'], 'listener keys');

      sub.remove();
      storage.close();
      expectEqual(existsMMKV(id), true, 'existsMMKV');
      expectEqual(deleteMMKV(id), true, 'deleteMMKV');
      expectEqual(existsMMKV(id), false, 'existsMMKV after delete');
    },
  ],
  [
    'All primitive types including bigint int64/uint64 and string lists',
    () => {
      const store = openTemporary();
      try {
        store.setInt32('i32', -2147483648);
        store.setUint32('u32', 4294967295);
        store.setInt64('i64', -9223372036854775808n);
        store.setUint64('u64', 18446744073709551615n);
        store.setFloat('f32', 1.5);
        store.setDouble('f64', Math.PI);
        store.setBytes('bytes', new Uint8Array([10, 20, 30]));
        store.setStrings('list', ['a', '', '日本語']);

        expectEqual(store.getInt32('i32'), -2147483648, 'int32');
        expectEqual(store.getUint32('u32'), 4294967295, 'uint32');
        expectEqual(store.getInt64('i64'), -9223372036854775808n, 'int64');
        expectEqual(store.getUint64('u64'), 18446744073709551615n, 'uint64');
        expectEqual(store.getFloat('f32'), 1.5, 'float');
        expectEqual(store.getDouble('f64'), Math.PI, 'double');
        expectEqual(Array.from(store.getBytes('bytes')!), [10, 20, 30], 'bytes');
        expectEqual(store.getStrings('list'), ['a', '', '日本語'], 'strings');
      } finally {
        store.close();
      }
    },
  ],
  [
    'Typed keys, Key.json with Standard Schema, and atomic update',
    () => {
      const store = openTemporary();
      try {
        type Settings = { theme: 'light' | 'dark'; fontSize: number };
        const schema: StandardSchemaV1<Settings> = {
          '~standard': {
            version: 1,
            vendor: 'e2e',
            validate(v) {
              if (
                typeof v === 'object' &&
                v !== null &&
                ((v as Settings).theme === 'light' || (v as Settings).theme === 'dark') &&
                typeof (v as Settings).fontSize === 'number'
              ) {
                return { value: v as Settings };
              }
              return { issues: [{ message: 'invalid settings' }] };
            },
          },
        };

        const settingsKey = Key.json('settings', {
          schema,
          default: { theme: 'light', fontSize: 16 },
        });
        expectEqual(store.get(settingsKey), { theme: 'light', fontSize: 16 }, 'default');
        store.update(settingsKey, (cur) => ({ ...cur, theme: 'dark', fontSize: 20 }));
        expectEqual(store.get(settingsKey), { theme: 'dark', fontSize: 20 }, 'updated');
      } finally {
        store.close();
      }
    },
  ],
  [
    'Exclusive lock batches notifications and forbids close inside lock',
    () => {
      const store = openTemporary();
      try {
        const batches: string[][] = [];
        const sub = store.subscribe((b) => batches.push([...b.keys].sort()));
        const result = store.withExclusiveLock((s) => {
          s.setString('a', '1');
          s.setString('b', '2');
          expectThrowsCode(() => s.close(), 'invalid-argument', 'close inside lock');
          return 99;
        });
        expectEqual(result, { locked: true, value: 99 }, 'lock result');
        expectEqual(batches, [['a', 'b']], 'batched listener');
        sub.cancel();
      } finally {
        store.close();
      }
    },
  ],
  [
    'Encryption, rekey, expiry, backup, and restore',
    () => {
      const base = defaultDirectory();
      const backupDir = `${base}-e2e-backup`;
      const store = open({
        directory: base,
        mode: Mode.SINGLE_PROCESS,
        id: 'rn-e2e.backup',
        encryption: { cipher: 'aes256', key: 'secret-1' },
      });
      try {
        store.removeAll();
        store.setString('keep', 'v1', { expiry: Expiry.never() });
        store.backUp(backupDir);
        store.setString('keep', 'v2');
        expectEqual(store.restore(backupDir), true, 'restore');
        expectEqual(store.getString('keep'), 'v1', 'restored value');
        store.rekey({ cipher: 'none' });
        expectEqual(store.isEncrypted, false, 'decrypted');
        expectEqual(store.getString('keep'), 'v1', 'after decrypt');
      } finally {
        store.close();
        directory(base).removeStore('rn-e2e.backup');
        directory(backupDir).removeStore('rn-e2e.backup');
      }
    },
  ],
];

export function runChecks(): CheckResult[] {
  return checks.map(([name, run]) => {
    try {
      run();
      return { name, passed: true };
    } catch (error) {
      return {
        name,
        passed: false,
        error: error instanceof Error ? error.message : String(error),
      };
    }
  });
}
