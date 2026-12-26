import assert from 'node:assert/strict';
import test from 'node:test';
import { createStore } from 'jotai/vanilla';
import { atomWithStorage, RESET } from 'jotai/vanilla/utils';
import { log, openTemporary, type LogMessage } from 'node-mhkv';
import { createMMKVStorage } from '../src/index.js';

test('one adapter infers each value type, respects getOnInit and follows MMKV changes', () => {
  using store = openTemporary();
  const storage = createMMKVStorage(store);
  store.setString('count', '7');
  store.setString('theme', '"dark"');
  const count = atomWithStorage('count', 0, storage, { getOnInit: true });
  const theme = atomWithStorage('theme', 'light', storage);
  const ui = createStore();
  const initial: number = ui.get(count);
  assert.equal(initial, 7);
  assert.equal(ui.get(theme), 'light');
  const unsubscribe = ui.sub(theme, () => {});
  assert.equal(ui.get(theme), 'dark');
  ui.set(theme, 'blue');
  assert.equal(store.getString('theme'), '"blue"');
  ui.set(count, (n) => n + 1);
  assert.equal(store.getString('count'), '8');
  store.setString('theme', '{');
  assert.equal(ui.get(theme), 'light');
  store.setString('theme', '"dark"');
  assert.equal(ui.get(theme), 'dark');
  ui.set(theme, RESET);
  assert.equal(store.contains('theme'), false);
  assert.equal(ui.get(theme), 'light');
  unsubscribe();
  if (false) {
    // @ts-expect-error A shared adapter must not widen the number atom.
    ui.set(count, '7');
  }
});

test('rejected writes warn without values and restore every mounted atom', (t) => {
  using store = openTemporary();
  store.setString('theme', '"original"');
  const warn = t.mock.method(console, 'warn', () => {});
  const theme = atomWithStorage('theme', 'light', createMMKVStorage(store));
  const first = createStore();
  const second = createStore();
  const stopFirst = first.sub(theme, () => {});
  const stopSecond = second.sub(theme, () => {});
  t.mock.method(store, 'setString', () => false);
  t.mock.method(store, 'remove', () => false);
  first.set(theme, 'private');
  assert.equal(first.get(theme), 'original');
  second.set(theme, RESET);
  assert.equal(second.get(theme), 'original');
  assert.deepEqual(warn.mock.calls.map((call) => call.arguments), [
    ['[mhkv-jotai] MMKV rejected setItem for key "theme"'],
    ['[mhkv-jotai] MMKV rejected removeItem for key "theme"'],
  ]);
  stopFirst();
  stopSecond();
});

test('resetting a missing key is silent, and a rejected write refreshes on remount', (t) => {
  using store = openTemporary();
  const warn = t.mock.method(console, 'warn', () => {});
  const count = atomWithStorage('count', 0, createMMKVStorage(store));
  const ui = createStore();
  ui.set(count, RESET);
  assert.equal(warn.mock.callCount(), 0);
  store.close();
  ui.set(count, 10);
  assert.equal(warn.mock.callCount(), 1);
  const stop = ui.sub(count, () => {});
  assert.equal(ui.get(count), 0);
  ui.set(count, 12);
  assert.equal(ui.get(count), 0);
  stop();
});

test('filtering a warning or throwing from a custom logger cannot prevent rollback', (t) => {
  using store = openTemporary();
  const ui = createStore();
  const name = atomWithStorage('name', 'guest', createMMKVStorage(store));
  const stop = ui.sub(name, () => {});
  const warn = t.mock.method(console, 'warn', () => {});
  t.mock.method(store, 'setString', () => false);
  const previous = log.minimumLevel;
  const seen: LogMessage[] = [];
  try {
    log.setHandler((message) => {
      seen.push(message);
      throw new Error('logger unavailable');
    });
    log.minimumLevel = 'error';
    ui.set(name, 'private');
    assert.equal(ui.get(name), 'guest');
    assert.equal(seen.length, 0);
    log.minimumLevel = 'warning';
    ui.set(name, 'private');
    assert.equal(ui.get(name), 'guest');
    assert.deepEqual(seen, [{
      level: 'warning', file: 'mhkv-jotai', functionName: 'setItem', line: 0,
      text: 'MMKV rejected setItem for key "name"',
    }]);
    assert.equal(warn.mock.callCount(), 0);
  } finally {
    log.setHandler(null);
    log.minimumLevel = previous;
    stop();
  }
});
