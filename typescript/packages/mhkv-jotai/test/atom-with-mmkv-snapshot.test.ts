import assert from 'node:assert/strict';
import test from 'node:test';
import { createStore, type Atom } from 'jotai/vanilla';
import type { KeyResult } from 'mhkv-core';
import { zodFields } from 'mhkv-zod';
import { Key, KeyCodingError, Mode, open, openTemporary } from 'node-mhkv';
import * as z from 'zod';
import { atomWithMMKV, atomWithMMKVSnapshot } from '../src/index.js';

const locale = Key.string('locale', { default: 'en' });
const settings = zodFields('settings', z.object({ volume: z.number() }), { separator: '/' });

test('one filtered subscription and one locked snapshot for a batch from another handle', (t) => {
  using store = openTemporary();
  using writer = open({ directory: store.directory, id: store.id, mode: Mode.SINGLE_PROCESS });
  const ui = createStore();
  const subscribe = t.mock.method(store, 'subscribe');
  const pair = atomWithMMKVSnapshot({ locale, volume: Key.double('volume') }, store);
  const seen: { locale: string; volume: number | undefined }[] = [];
  const stop = ui.sub(pair, () => seen.push(ui.get(pair)));
  const other = ui.sub(pair, () => {});
  assert.equal(subscribe.mock.callCount(), 1);
  const cancel = t.mock.method(subscribe.mock.calls[0]!.result!, 'cancel');
  assert.deepEqual(ui.get(pair), { locale: 'en', volume: undefined });
  seen.length = 0;
  const lock = t.mock.method(store, 'withExclusiveLock');
  writer.setDouble('settings/other', 5);
  writer.withExclusiveLock((s) => {
    s.set(locale, 'fr');
    s.setDouble('volume', 0.8);
  });
  assert.equal(lock.mock.callCount(), 1);
  assert.deepEqual(seen, [{ locale: 'fr', volume: 0.8 }]);
  stop();
  assert.equal(cancel.mock.callCount(), 0);
  writer.clearAll();
  assert.deepEqual(ui.get(pair), { locale: 'en', volume: undefined });
  other();
  assert.equal(cancel.mock.callCount(), 1);
});

test('schema groups follow field writes and a failed decode can stay local to one key', () => {
  using store = openTemporary();
  const ui = createStore();
  const keys = { locale, settings, user: Key.json<string>('user') };
  const pair = atomWithMMKVSnapshot(keys, store);
  const results: Atom<{
    locale: string;
    settings: KeyResult<{ volume: number } | undefined>;
    user: KeyResult<string | undefined>;
  }> = atomWithMMKVSnapshot(keys, store, { errors: 'result' });
  const stop = ui.sub(pair, () => {});
  const stopResults = ui.sub(results, () => {});
  const volume = atomWithMMKV(settings.fields.volume, store);
  ui.set(volume, 0.4);
  assert.deepEqual(ui.get(pair).settings, { volume: 0.4 });
  store.setString('user', '{');
  assert.throws(() => ui.get(pair), KeyCodingError);
  assert.equal(ui.get(results).user.ok, false);
  assert.deepEqual(ui.get(results).settings, { ok: true, value: { volume: 0.4 } });
  store.set(keys.user, 'Ada');
  assert.equal(ui.get(pair).user, 'Ada');
  store.close();
  assert.deepEqual(ui.get(pair), { locale: 'en', settings: undefined, user: undefined });
  assert.deepEqual(ui.get(results).user, { ok: true, value: undefined });
  stop();
  stopResults();
  if (false) {
    // @ts-expect-error Snapshots are read-only.
    ui.set(pair, {});
  }
});

test('a snapshot mounted during suspension reads defaults and recovers on resume', () => {
  using store = openTemporary({ mode: Mode.MULTI_PROCESS });
  const ui = createStore();
  const user = Key.json<string>('user');
  store.set(locale, 'fr');
  store.set(user, 'Ada');
  store.suspend();
  const pair = atomWithMMKVSnapshot({ locale, user }, store, { errors: 'result' });
  const stop = ui.sub(pair, () => {});
  assert.deepEqual(ui.get(pair), { locale: 'en', user: { ok: true, value: undefined } });
  store.resume();
  assert.deepEqual(ui.get(pair), { locale: 'fr', user: { ok: true, value: 'Ada' } });
  stop();
});
