import { Effect, Schema } from 'effect';
import { AtomRegistry, Reactivity } from 'effect/reactivity';
import { createStore } from 'jotai/vanilla';
import { atomWithStorage, RESET } from 'jotai/vanilla/utils';
import { fromStore, schemaFields, schemaKey } from 'mhkv-effect';
import * as MhkvAtom from 'mhkv-effect/Atom';
import * as MhkvReactivity from 'mhkv-effect/Reactivity';
import { atomWithMMKV, atomWithMMKVSnapshot, createMMKVStorage } from 'mhkv-jotai';
import { valibotFields, valibotKey } from 'mhkv-valibot';
import { zodFields, zodKey } from 'mhkv-zod';
import {
  createMMKV,
  defaultDirectory,
  deleteMMKV,
  directory,
  existsMMKV,
  Expiry,
  Key,
  KeyCodingError,
  MMKVError,
  Mode,
  open,
  openTemporary,
  type StandardSchemaV1,
} from 'react-native-mhkv';
import * as v from 'valibot';
import * as z from 'zod';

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
    'Zod, Valibot and Effect schemas as keys',
    () => {
      const store = openTemporary();
      try {
        const date = new Date(5);
        const epochDate = z.codec(z.number(), z.date(), {
          decode: (ms) => new Date(ms),
          encode: (d) => d.getTime(),
        });
        const viaZod = zodKey('zod', z.object({ at: epochDate }));
        const viaValibot = valibotKey(Key.string('valibot'), v.picklist(['light', 'dark']));
        const viaEffect = schemaKey('effect', Schema.Struct({ at: Schema.Date }));

        expectEqual(store.set(viaZod, { at: date }), true, 'zod write');
        expectEqual(store.getString('zod'), '{"at":5}', 'zod stored');
        expectEqual(store.get(viaZod)?.at.getTime(), 5, 'zod read');
        expectEqual(store.set(viaValibot, 'dark'), true, 'valibot write');
        expectEqual(store.getString('valibot'), 'dark', 'valibot stored');
        expectEqual(store.get(viaValibot), 'dark', 'valibot read');
        expectEqual(store.set(viaEffect, { at: date }), true, 'effect write');
        expectEqual(store.get(viaEffect)?.at.getTime(), 5, 'effect read');

        store.setString('valibot', 'pink');
        let failed = false;
        try {
          store.get(viaValibot);
        } catch (error) {
          failed = error instanceof KeyCodingError;
        }
        expectEqual(failed, true, 'invalid value');
      } finally {
        store.close();
      }
    },
  ],
  [
    'Objects stored with a key for each field',
    () => {
      const store = openTemporary();
      try {
        const value = { size: 14, sync: { isOn: true }, tags: ['a'] };
        const keys = [
          zodFields(
            'zod',
            z.object({
              size: z.number(),
              sync: z.object({ isOn: z.boolean() }),
              tags: z.array(z.string()),
            }),
          ),
          valibotFields(
            'valibot',
            v.object({
              size: v.number(),
              sync: v.object({ isOn: v.boolean() }),
              tags: v.array(v.string()),
            }),
          ),
        ];
        for (const key of keys) {
          let changes = 0;
          const sub = store.subscribeKey(key, () => changes++);
          expectEqual(store.get(key), undefined, `${key.name} missing`);
          expectEqual(store.set(key, value), true, `${key.name} write`);
          expectEqual(changes, 1, `${key.name} changes`);
          expectEqual(store.get(key), value, `${key.name} read`);
          expectEqual(store.getDouble(`${key.name}.size`), 14, `${key.name} number`);
          expectEqual(store.getBoolean(`${key.name}.sync.isOn`), true, `${key.name} nested`);
          expectEqual(store.getString(`${key.name}.tags`), '["a"]', `${key.name} array`);
          expectEqual(store.set(key.fields.sync.isOn, false), true, `${key.name} field`);
          expectEqual(store.get(key)?.sync.isOn, false, `${key.name} after field`);
          expectEqual(store.remove(key), true, `${key.name} removal`);
          sub.cancel();
        }

        const viaEffect = schemaFields(
          'effect',
          Schema.Struct({ at: Schema.Date, icon: Schema.optionalKey(Schema.Uint8Array) }),
        );
        store.set(viaEffect, { at: new Date(5), icon: new Uint8Array([1]) });
        expectEqual(store.getString('effect.at'), '1970-01-01T00:00:00.005Z', 'effect date');
        expectEqual(store.getBytes('effect.icon')?.length, 1, 'effect bytes');
        expectEqual(store.get(viaEffect)?.at.getTime(), 5, 'effect read');
        expectEqual(store.getAllKeys().length, 2, 'keys left');
      } finally {
        store.close();
      }
    },
  ],
  [
    'Effect snapshots, atoms and reactive queries follow one batch',
    () => {
      const raw = openTemporary();
      const store = fromStore(raw);
      const registry = AtomRegistry.make();
      try {
        const count = Key.double('count', { default: 0 });
        const name = Key.string('name', { default: 'guest' });
        const pair = MhkvAtom.snapshot(store, { count, name });
        registry.mount(pair);
        expectEqual(registry.get(pair), { count: 0, name: 'guest' }, 'initial snapshot');
        const check = Effect.gen(function* () {
          const service = yield* Reactivity.Reactivity;
          let changes = 0;
          const cancel = service.registerUnsafe(['profile'], () => changes++);
          try {
            yield* MhkvReactivity.connect(store, { profile: [count, name] });
            raw.withExclusiveLock((s) => {
              s.set(count, 2);
              s.set(name, 'blob');
            });
            expectEqual(changes, 1, 'invalidations');
            const snapshot = yield* store.snapshot({ count, name });
            expectEqual(snapshot, { count: 2, name: 'blob' }, 'snapshot');
            expectEqual(registry.get(pair), snapshot, 'atom');
          } finally {
            cancel();
          }
        });
        Effect.runSync(check.pipe(Effect.scoped, Effect.provide(Reactivity.layer)));
      } finally {
        registry.dispose();
        raw.close();
      }
    },
  ],
  [
    'Jotai storage, typed updates and snapshots follow JSI writes',
    () => {
      const store = openTemporary();
      const ui = createStore();
      const count = Key.int32('count', { default: 0 });
      const name = Key.string('name');
      const counter = atomWithMMKV(count, store);
      const pair = atomWithMMKVSnapshot({ count, name }, store);
      const enabled = atomWithStorage('enabled', false, createMMKVStorage(store));
      const stopPair = ui.sub(pair, () => {});
      const stopEnabled = ui.sub(enabled, () => {});
      try {
        expectEqual(ui.get(counter), 0, 'initial count');
        store.withExclusiveLock((s) => {
          s.set(count, 4);
          s.set(name, 'blob');
          s.setString('enabled', 'true');
        });
        expectEqual(ui.get(enabled), true, 'JSON storage');
        expectEqual(ui.set(counter, (n) => n + 1), true, 'typed update');
        expectEqual(ui.get(pair), { count: 5, name: 'blob' }, 'snapshot');
        expectEqual(ui.set(counter, RESET), true, 'reset');
        expectEqual(ui.get(pair).count, 0, 'reset to default');
      } finally {
        stopEnabled();
        stopPair();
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
    'External changes, compaction, and what a change batch says',
    () => {
      const store = openTemporary({
        mode: Mode.MULTI_PROCESS,
        externalChanges: { pollingEveryMs: 100, notifications: false },
        compaction: { opportunisticAfterMs: 100 },
      });
      const batches: unknown[] = [];
      const sub = store.subscribe((b) =>
        batches.push([b.kind, b.reason ?? null, b.hasChangeCandidatesUnder('user')]),
      );
      store.setString('user.name', 'blob');
      store.setString('other', 'blob');
      store.close();
      sub.cancel();
      expectEqual(
        batches,
        [
          ['local-keys', null, true],
          ['local-keys', null, false],
          ['whole-store', 'closed', true],
        ],
        'batches',
      );
      expectThrowsCode(
        () => openTemporary({ compaction: { opportunisticAfterMs: 0 } }),
        'invalid-argument',
        'compaction interval',
      );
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
