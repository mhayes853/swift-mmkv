import assert from 'node:assert/strict';
import test from 'node:test';
import { Mode, open } from '../src/index.js';

const interopDir = process.env.SWIFTMMKV_INTEROP_DIRECTORY;
const encryptionKey = 'interop-secret';

function openInterop(id: string, encrypted: boolean) {
  return open({
    directory: interopDir!,
    mode: Mode.SINGLE_PROCESS,
    id: encrypted ? `${id}-encrypted` : id,
    encryption: encrypted ? { cipher: 'aes256', key: encryptionKey } : undefined,
  });
}

test('interop: reads stores written by Swift and writes stores for Swift to read', {
  skip: !interopDir,
}, () => {
  for (const encrypted of [false, true]) {
    // 1. Read store written by Tests/SwiftMMKVTests/BindingInteropTests.swift
    using fromSwift = openInterop('written-by-swift', encrypted);
    assert.equal(fromSwift.getBoolean('bool'), true);
    assert.equal(fromSwift.getInt32('int32'), -2147483648);
    assert.equal(fromSwift.getUint32('uint32'), 4294967295);
    assert.equal(fromSwift.getInt64('int64'), -9223372036854775808n);
    assert.equal(fromSwift.getUint64('uint64'), 18446744073709551615n);
    assert.equal(fromSwift.getFloat('float'), 1.5);
    assert.equal(fromSwift.getDouble('double'), Math.PI);
    assert.equal(fromSwift.getString('string'), 'blob ✓ 日本語');
    assert.equal(fromSwift.getString('empty'), '');
    assert.deepEqual(fromSwift.getBytes('bytes'), new Uint8Array([0, 1, 2, 254, 255]));
    assert.deepEqual(fromSwift.getStrings('strings'), ['a', '', 'ç']);
    assert.equal(fromSwift.getDouble('number'), 42);
    assert.equal(fromSwift.count, 12);

    // 2. Write the exact same values for Swift's BindingInteropTests to read back.
    using toSwift = openInterop('written-by-typescript', encrypted);
    toSwift.removeAll();
    assert.equal(toSwift.setBoolean('bool', true), true);
    assert.equal(toSwift.setInt32('int32', -2147483648), true);
    assert.equal(toSwift.setUint32('uint32', 4294967295), true);
    assert.equal(toSwift.setInt64('int64', -9223372036854775808n), true);
    assert.equal(toSwift.setUint64('uint64', 18446744073709551615n), true);
    assert.equal(toSwift.setFloat('float', 1.5), true);
    assert.equal(toSwift.setDouble('double', Math.PI), true);
    assert.equal(toSwift.setString('string', 'blob ✓ 日本語'), true);
    assert.equal(toSwift.setString('empty', ''), true);
    assert.equal(toSwift.setBytes('bytes', new Uint8Array([0, 1, 2, 254, 255])), true);
    assert.equal(toSwift.setStrings('strings', ['a', '', 'ç']), true);
    assert.equal(toSwift.setDouble('number', 42), true);
    assert.equal(toSwift.count, 12);
  }
});
