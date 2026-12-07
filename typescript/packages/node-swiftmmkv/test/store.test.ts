import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import {
  createMMKV,
  deleteMMKV,
  directory,
  existsMMKV,
  Expiry,
  Key,
  log,
  MMKVError,
  Mode,
  open,
  openTemporary,
  subscribeToIntegrityFailures,
  type StandardSchemaV1,
} from '../src/index.js';

function makeTempDir(prefix = 'swiftmmkv-node-'): string {
  return fs.mkdtempSync(path.join(os.tmpdir(), prefix));
}

test('primitive types, missing vs zero/empty, and large buffer retry', () => {
  using store = openTemporary();

  // Missing keys return undefined.
  assert.equal(store.getBoolean('missing'), undefined);
  assert.equal(store.getInt32('missing'), undefined);
  assert.equal(store.getUint32('missing'), undefined);
  assert.equal(store.getInt64('missing'), undefined);
  assert.equal(store.getUint64('missing'), undefined);
  assert.equal(store.getFloat('missing'), undefined);
  assert.equal(store.getDouble('missing'), undefined);
  assert.equal(store.getString('missing'), undefined);
  assert.equal(store.getBytes('missing'), undefined);
  assert.equal(store.getBuffer('missing'), undefined);
  assert.equal(store.getStrings('missing'), undefined);
  assert.equal(store.valueSize('missing'), undefined);

  // Zero/empty/false values are distinct from missing.
  assert.equal(store.setBoolean('false', false), true);
  assert.equal(store.setBoolean('true', true), true);
  assert.equal(store.setInt32('i32_zero', 0), true);
  assert.equal(store.setInt32('i32_min', -2147483648), true);
  assert.equal(store.setUint32('u32_max', 4294967295), true);
  assert.equal(store.setInt64('i64_min', -9223372036854775808n), true);
  assert.equal(store.setUint64('u64_max', 18446744073709551615n), true);
  assert.equal(store.setFloat('f32', 1.5), true);
  assert.equal(store.setDouble('f64', Math.PI), true);
  assert.equal(store.setString('empty', ''), true);
  assert.equal(store.setString('utf8', 'blob ✓ 日本語 👋'), true);
  assert.equal(store.setBytes('empty_bytes', new Uint8Array(0)), true);
  assert.equal(store.setBytes('bytes', new Uint8Array([0, 1, 2, 254, 255])), true);
  assert.equal(store.setStrings('empty_list', []), true);
  assert.equal(store.setStrings('strings', ['a', '', 'ç', '日本語']), true);

  assert.equal(store.getBoolean('false'), false);
  assert.equal(store.getBoolean('true'), true);
  assert.equal(store.getInt32('i32_zero'), 0);
  assert.equal(store.getInt32('i32_min'), -2147483648);
  assert.equal(store.getUint32('u32_max'), 4294967295);
  assert.equal(store.getInt64('i64_min'), -9223372036854775808n);
  assert.equal(store.getUint64('u64_max'), 18446744073709551615n);
  assert.equal(store.getFloat('f32'), 1.5);
  assert.equal(store.getDouble('f64'), Math.PI);
  assert.equal(store.getNumber('f64'), Math.PI);
  assert.equal(store.getString('empty'), '');
  assert.equal(store.getString('utf8'), 'blob ✓ 日本語 👋');
  assert.deepEqual(store.getBytes('empty_bytes'), new Uint8Array(0));
  assert.deepEqual(store.getBytes('bytes'), new Uint8Array([0, 1, 2, 254, 255]));
  assert.deepEqual(new Uint8Array(store.getBuffer('bytes')!), new Uint8Array([0, 1, 2, 254, 255]));
  assert.equal(store.valueSize('bytes'), 5);
  assert.deepEqual(store.getStrings('empty_list'), []);
  assert.deepEqual(store.getStrings('strings'), ['a', '', 'ç', '日本語']);

  // Large string/bytes/list exercise the variable-size buffer retry loop (> stack buffer).
  const bigStr = 'x'.repeat(128 * 1024);
  const bigBytes = new Uint8Array(128 * 1024);
  bigBytes.fill(0xab);
  const bigList = Array.from({ length: 200 }, (_, i) => `item-${i}-${'z'.repeat(30)}`);

  assert.equal(store.setString('big_str', bigStr), true);
  assert.equal(store.setBytes('big_bytes', bigBytes), true);
  assert.equal(store.setStrings('big_list', bigList), true);

  assert.equal(store.getString('big_str'), bigStr);
  assert.deepEqual(store.getBytes('big_bytes'), bigBytes);
  assert.deepEqual(store.getStrings('big_list'), bigList);
});

test('typed keys, JSON convenience keys, Standard Schema, and atomic update', () => {
  using store = openTemporary();

  const username = Key.string('username');
  const volume = Key.double('volume', { default: 0.5 });
  const counter = Key.int64('counter', { default: 0n });

  type Prefs = { theme: 'light' | 'dark'; fontSize: number };
  const prefsSchema: StandardSchemaV1<Prefs> = {
    '~standard': {
      version: 1,
      vendor: 'test',
      validate(v) {
        if (
          typeof v === 'object' &&
          v !== null &&
          ((v as Prefs).theme === 'light' || (v as Prefs).theme === 'dark') &&
          typeof (v as Prefs).fontSize === 'number'
        ) {
          return { value: v as Prefs };
        }
        return { issues: [{ message: 'invalid Prefs' }] };
      },
    },
  };
  const prefs = Key.json('prefs', {
    schema: prefsSchema,
    default: { theme: 'light', fontSize: 16 },
  });

  assert.equal(store.get(username), undefined);
  assert.equal(store.get(volume), 0.5);
  assert.deepEqual(store.get(prefs), { theme: 'light', fontSize: 16 });

  assert.equal(store.set(username, 'alice'), true);
  assert.equal(store.set(prefs, { theme: 'dark', fontSize: 18 }), true);
  assert.equal(store.update(counter, (c) => c + 10n), true);
  assert.equal(store.update(counter, (c) => c + 5n), true);

  assert.equal(store.get(username), 'alice');
  assert.equal(store.get(counter), 15n);
  assert.deepEqual(store.get(prefs), { theme: 'dark', fontSize: 18 });

  // Returning undefined from update removes the key.
  assert.equal(store.update(username, () => undefined), true);
  assert.equal(store.contains(username), false);

  // One-off setJSON / getJSON.
  assert.equal(store.setJSON('meta', { ok: true, n: 3 }), true);
  assert.deepEqual(store.getJSON('meta'), { ok: true, n: 3 });
});

test('keys, prefix operations, removal, importAll, and iteration', () => {
  using store = openTemporary();
  store.setString('settings', 'root');
  store.setString('settings.theme', 'dark');
  store.setDouble('settings.fontSize', 16);
  store.setString('settingsOther', 'keep');
  store.setString('user/name', 'bob');
  store.setString('user/email', 'bob@example.com');

  assert.equal(store.count, 6);
  assert.equal(store.keys.size, 6);
  assert.equal([...store].length, 6);
  assert.deepEqual(
    store.keysUnder('settings').sort(),
    ['settings', 'settings.fontSize', 'settings.theme'],
  );
  assert.deepEqual(store.keysUnder('user', '/').sort(), ['user/email', 'user/name']);

  store.removeUnder('settings');
  assert.equal(store.contains('settings.theme'), false);
  assert.equal(store.contains('settingsOther'), true);

  store.removeMany(['user/name', 'user/email']);
  assert.equal(store.count, 1);

  using dst = openTemporary();
  assert.equal(dst.importAll(store), 1);
  assert.equal(dst.getString('settingsOther'), 'keep');

  assert.equal(store.remove('nonexistent'), false);
  assert.equal(store.remove('settingsOther'), true);
  assert.equal(store.count, 0);
});

test('writes report failure as false without throwing', () => {
  const dir = makeTempDir();
  try {
    const writable = open({ directory: dir, mode: Mode.SINGLE_PROCESS, id: 'limits', itemSizeLimit: 32 });
    assert.equal(writable.setString('', 'empty-key-rejected'), false);
    assert.equal(writable.setString('big', 'x'.repeat(256)), false);
    assert.equal(writable.setString('nan-exp', 'v', { expiry: Expiry.after(Number.NaN) }), false);
    assert.equal(writable.setString('ok', 'hi'), true);
    writable.close();

    // Closed store: reads return undefined, writes return false, status ops throw store-is-closed.
    assert.equal(writable.isClosed, true);
    assert.equal(writable.getString('ok'), undefined);
    assert.equal(writable.setString('ok', 'nope'), false);
    assert.throws(
      () => writable.disableExpiry(),
      (e: unknown) => e instanceof MMKVError && e.code === 'store-is-closed',
    );
    writable.close(); // idempotent

    // Read-only store rejects writes without throwing.
    using ro = open({ directory: dir, mode: Mode.SINGLE_PROCESS, id: 'limits', readOnly: true });
    assert.equal(ro.isReadOnly, true);
    assert.equal(ro.getString('ok'), 'hi');
    assert.equal(ro.setString('ok', 'modified'), false);
    assert.throws(
      () => ro.rekey({ cipher: 'aes128', key: 'secret' }),
      (e: unknown) => e instanceof MMKVError && e.code === 'rekey-failed',
    );
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('expiry, disableExpiry, maintenance, encryption, and rekey', async () => {
  const dir = makeTempDir();
  try {
    using store = open({
      directory: dir,
      mode: Mode.SINGLE_PROCESS,
      id: 'exp',
      encryption: { cipher: 'aes256', key: 'secret-key-1' },
      compareBeforeSet: true,
    });
    assert.equal(store.isEncrypted, true);
    assert.equal(store.isExpiryEnabled, false);

    assert.equal(store.setString('temp', 'soon', { expiry: Expiry.after(1) }), true);
    assert.equal(store.setString('perm', 'stay', { expiry: Expiry.never() }), true);
    assert.equal(store.isExpiryEnabled, true);
    assert.equal(store.getString('temp'), 'soon');

    await new Promise((r) => setTimeout(r, 1200));
    assert.equal(store.getString('temp'), undefined);
    assert.equal(store.getString('perm'), 'stay');

    store.disableExpiry();
    assert.equal(store.isExpiryEnabled, false);
    assert.equal(store.getString('perm'), 'stay');

    // Maintenance
    assert.ok(store.byteSize > 0);
    assert.ok(store.usedByteSize > 0);
    assert.equal(store.size, store.byteSize);
    store.trim();
    store.sync();
    store.releaseMemory();
    assert.equal(store.getString('perm'), 'stay');

    // Rekey to AES-128 then none
    store.rekey({ cipher: 'aes128', key: 'new-key' });
    assert.equal(store.isEncrypted, true);
    assert.equal(store.getString('perm'), 'stay');
    store.rekey({ cipher: 'none' });
    assert.equal(store.isEncrypted, false);
    assert.equal(store.getString('perm'), 'stay');
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('directories, backups, restore, and status errors', () => {
  const dirPath = makeTempDir('swiftmmkv-dir-');
  const backupPath = makeTempDir('swiftmmkv-bak-');
  try {
    const dir = directory(dirPath);
    const backup = directory(backupPath);

    assert.equal(dir.containsStore('s1'), false);

    const s1 = open({ directory: dirPath, mode: Mode.SINGLE_PROCESS, id: 's1' });
    s1.setString('k', 'v1');
    assert.equal(dir.containsStore('s1'), true);
    assert.equal(dir.isStoreValid('s1'), true);

    // Cannot remove open store.
    assert.throws(
      () => dir.removeStore('s1'),
      (e: unknown) => e instanceof MMKVError && e.code === 'store-is-open',
    );
    assert.throws(
      () => dir.removeAllStores(),
      (e: unknown) => e instanceof MMKVError && e.code === 'stores-are-open',
    );

    // Backup to same directory fails.
    assert.throws(
      () => s1.backUp(dir),
      (e: unknown) => e instanceof MMKVError && e.code === 'backup-is-store-directory',
    );

    // Backup and restore on open store.
    s1.backUp(backup);
    assert.equal(backup.containsStore('s1'), true);
    s1.setString('k', 'v2');
    assert.equal(s1.restore(backup), true);
    assert.equal(s1.getString('k'), 'v1');

    // Close and use directory-level operations.
    s1.close();
    assert.equal(dir.backUpStore('s1', backup), true);
    assert.equal(dir.removeStore('s1'), true);
    assert.equal(dir.containsStore('s1'), false);
    assert.equal(dir.restoreStore('s1', backup), true);
    assert.equal(dir.containsStore('s1'), true);

    assert.equal(dir.backUpAllStores(backup), 1);
    assert.equal(dir.removeAllStores(), 1);
    assert.equal(dir.restoreAllStores(backup), 1);

    // Corrupt a payload byte (MMKV checksums only the used prefix, not trailing page padding).
    const backupFile = path.join(backupPath, 's1');
    const data = fs.readFileSync(backupFile);
    data[5] = (data[5]! ^ 0xff) & 0xff;
    fs.writeFileSync(backupFile, data);
    assert.equal(backup.isStoreValid('s1'), false);
    assert.throws(
      () => dir.restoreStore('s1', backup),
      (e: unknown) => e instanceof MMKVError && e.code === 'backup-invalid',
    );

    // Invalid encryption key & empty id/directory errors.
    assert.throws(
      () => open({ directory: '', mode: Mode.SINGLE_PROCESS }),
      (e: unknown) => e instanceof MMKVError && e.code === 'open-failed',
    );
    assert.throws(
      () =>
        open({
          directory: dirPath,
          mode: Mode.SINGLE_PROCESS,
          id: 'badkey',
          encryption: { cipher: 'aes128', key: '' },
        }),
      (e: unknown) => e instanceof MMKVError && e.code === 'invalid-encryption-key',
    );
    assert.throws(
      () => open({ directory: dirPath, mode: 'invalid' as Mode }),
      (e: unknown) => e instanceof MMKVError && e.code === 'invalid-argument',
    );

    // Suspended store status error.
    using mp = open({ directory: dirPath, mode: Mode.MULTI_PROCESS, id: 'mp' });
    mp.suspend();
    assert.equal(mp.isSuspended, true);
    assert.throws(
      () => mp.backUp(backup),
      (e: unknown) => e instanceof MMKVError && e.code === 'store-is-suspended',
    );
    mp.resume();
    assert.equal(mp.isSuspended, false);
  } finally {
    fs.rmSync(dirPath, { recursive: true, force: true });
    fs.rmSync(backupPath, { recursive: true, force: true });
  }
});

test('exclusive lock batches notifications, propagates errors, and forbids close inside lock', () => {
  using store = openTemporary();
  const batches: string[][] = [];
  using sub = store.subscribe((b) => batches.push([...b.keys].sort()));

  const res = store.withExclusiveLock((s) => {
    s.setString('a', '1');
    s.setString('b', '2');
    // Recursive lock re-entry
    const inner = s.withExclusiveLock((s2) => {
      s2.setString('c', '3');
      return 42;
    });
    assert.deepEqual(inner, { locked: true, value: 42 });
    assert.equal(batches.length, 0); // deferred until outermost lock exits
    return 'done';
  });

  assert.deepEqual(res, { locked: true, value: 'done' });
  assert.deepEqual(batches, [['a', 'b', 'c']]);

  // Error inside locked block propagates cleanly and releases lock.
  assert.throws(
    () =>
      store.withExclusiveLock(() => {
        throw new Error('boom inside lock');
      }),
    /boom inside lock/,
  );
  // Store remains usable afterwards.
  assert.equal(store.setString('after', 'ok'), true);

  // Closing inside lock throws without touching C.
  assert.throws(
    () =>
      store.withExclusiveLock((s) => {
        s.close();
      }),
    (e: unknown) => e instanceof MMKVError && e.code === 'invalid-argument',
  );
  assert.equal(store.isClosed, false);

  sub.cancel();
});

test('react-native-mmkv v4 drop-in compatibility surface', () => {
  const dir = makeTempDir('swiftmmkv-rn-compat-');
  try {
    const mmkv = createMMKV({ id: 'compat', path: dir, encryptionKey: 'my-key' });
    assert.equal(mmkv.id, 'compat');
    assert.equal(mmkv.isEncrypted, true);
    assert.equal(existsMMKV('compat', dir), true);

    const changed: string[] = [];
    const listener = mmkv.addOnValueChangedListener((k) => changed.push(k));

    mmkv.set('str', 'hello');
    mmkv.set('num', 42.5);
    mmkv.set('bool', true);
    mmkv.set('buf', new Uint8Array([9, 8, 7]).buffer);

    assert.equal(mmkv.getString('str'), 'hello');
    assert.equal(mmkv.getNumber('num'), 42.5);
    assert.equal(mmkv.getBoolean('bool'), true);
    assert.deepEqual(Array.from(new Uint8Array(mmkv.getBuffer('buf')!)), [9, 8, 7]);
    assert.deepEqual(mmkv.getAllKeys().sort(), ['bool', 'buf', 'num', 'str']);
    assert.deepEqual(changed, ['str', 'num', 'bool', 'buf']);

    mmkv.recrypt('other-key');
    assert.equal(mmkv.getString('str'), 'hello');
    mmkv.recrypt(undefined);
    assert.equal(mmkv.isEncrypted, false);
    assert.equal(mmkv.getString('str'), 'hello');

    listener.remove();
    mmkv.clearAll();
    assert.deepEqual(mmkv.getAllKeys(), []);

    mmkv.close();
    assert.equal(deleteMMKV('compat', dir), true);
    assert.equal(existsMMKV('compat', dir), false);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('logging handler and integrity failure subscription', () => {
  const dir = makeTempDir('swiftmmkv-log-');
  const prevLevel = log.minimumLevel;
  const messages: string[] = [];
  const failures: { id: string; kind: string }[] = [];

  try {
    log.minimumLevel = 'info';
    assert.equal(log.minimumLevel, 'info');
    log.setHandler((msg) => {
      messages.push(`${msg.level}:${msg.text}`);
    });

    using intSub = subscribeToIntegrityFailures((f) => failures.push(f));

    const s = open({ directory: dir, mode: Mode.SINGLE_PROCESS, id: 'corrupt-me' });
    s.setString('k', 'hello world');
    s.close();

    // Corrupt a payload byte so the next open triggers a checksum integrity failure.
    const file = path.join(dir, 'corrupt-me');
    const buf = fs.readFileSync(file);
    buf[5] = (buf[5]! ^ 0xff) & 0xff;
    fs.writeFileSync(file, buf);

    using s2 = open({
      directory: dir,
      mode: Mode.SINGLE_PROCESS,
      id: 'corrupt-me',
      recovery: 'discard',
    });
    assert.equal(s2.getString('k'), undefined);

    assert.ok(messages.length > 0, 'Expected MMKV log messages to be captured');
    assert.ok(
      failures.some((f) => f.id === 'corrupt-me' && f.kind === 'checksum'),
      `Expected checksum integrity failure for corrupt-me, got ${JSON.stringify(failures)}`,
    );

    intSub.cancel();
  } finally {
    log.setHandler(null);
    log.minimumLevel = prevLevel;
    fs.rmSync(dir, { recursive: true, force: true });
  }
});
