import assert from 'node:assert/strict';
import test from 'node:test';
import { atom, createStore } from 'jotai/vanilla';
import { RESET } from 'jotai/vanilla/utils';
import type { KeyResult } from 'mhkv-core';
import { zodKey } from 'mhkv-zod';
import { Expiry, Key, KeyCodingError, openTemporary } from 'node-mhkv';
import * as z from 'zod';
import { atomWithMMKV } from '../src/index.js';

const count = Key.int32('count', { default: 0 });

test('unmounted updates read under the lock and invalidate the cached value', (t) => {
  using store = openTemporary();
  const ui = createStore();
  const counter = atomWithMMKV(count, store);
  assert.equal(ui.get(counter), 0);
  store.set(count, 10);
  const lock = t.mock.method(store, 'withExclusiveLock');
  const write = t.mock.method(store, 'setInt32');
  const options = { expiry: Expiry.after(60) };
  const accepted: boolean = ui.set(counter, (n) => n + 1, options);
  assert.equal(accepted, true);
  assert.equal(lock.mock.callCount(), 1);
  assert.deepEqual(write.mock.calls[0]?.arguments, ['count', 11, options]);
  assert.equal(ui.get(counter), 11);
  assert.equal(store.getInt32('count'), 11);
  assert.equal(ui.set(counter, () => RESET), true);
  assert.equal(ui.get(counter), 0);
  assert.equal(ui.set(counter, RESET), false);
  assert.equal(ui.set(counter, () => RESET), false);
  if (false) {
    // @ts-expect-error Missing values are removed with RESET.
    ui.set(counter, undefined);
    // @ts-expect-error An updater must be synchronous.
    ui.set(counter, async (n: number) => n + 1);
  }
});

test('derived consumers see accepted values, remounts, and closure', () => {
  using store = openTemporary();
  const ui = createStore();
  const name = atomWithMMKV(Key.string('name'), store);
  const greeting = atom((get) => 'Hello ' + (get(name) ?? 'Guest'));
  const seen: string[] = [];
  const stop = ui.sub(greeting, () => seen.push(ui.get(greeting)));
  assert.equal(ui.get(name), undefined);
  assert.equal(ui.set(name, (previous) => previous ?? 'Ada'), true);
  assert.equal(ui.set(name, RESET), true);
  stop();
  store.setString('name', 'Sam');
  assert.deepEqual(seen, ['Hello Ada', 'Hello Guest']);
  const again = ui.sub(greeting, () => {});
  assert.equal(ui.get(name), 'Sam');
  store.close();
  assert.equal(ui.get(name), undefined);
  assert.equal(ui.set(name, 'rejected'), false);
  assert.equal(ui.set(name, () => assert.fail('no lock')), false);
  assert.equal(ui.get(name), undefined);
  again();
});

test('coded reads throw or return a recoverable result, and writes always validate', () => {
  using store = openTemporary();
  const ui = createStore();
  const key = zodKey('age', z.number().positive());
  const age = atomWithMMKV(key, store);
  const result = atomWithMMKV(key, store, { errors: 'result' });
  const stop = ui.sub(age, () => {});
  const stopResult = ui.sub(result, () => {});
  const initial: KeyResult<number | undefined> = ui.get(result);
  assert.deepEqual(initial, { ok: true, value: undefined });
  store.setString('age', '{');
  assert.throws(() => ui.get(age), KeyCodingError);
  const bad = ui.get(result);
  assert.ok(!bad.ok && bad.error instanceof KeyCodingError);
  assert.throws(() => ui.set(result, (n) => n ?? 1), KeyCodingError);
  assert.throws(() => ui.set(age, -1), KeyCodingError);
  assert.equal(ui.set(result, 12), true);
  assert.equal(ui.get(age), 12);
  assert.deepEqual(ui.get(result), { ok: true, value: 12 });
  stop();
  stopResult();
});
