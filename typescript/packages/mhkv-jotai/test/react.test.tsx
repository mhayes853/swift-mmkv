import assert from 'node:assert/strict';
import test, { type TestContext } from 'node:test';
import { Provider, useAtom, useAtomValue, useSetAtom } from 'jotai';
import { atomWithStorage, RESET } from 'jotai/utils';
import { JSDOM } from 'jsdom';
import { Key, openTemporary } from 'node-mhkv';
import { act, StrictMode, type ReactNode } from 'react';
import { atomWithMMKV, atomWithMMKVSnapshot, createMMKVStorage } from '../src/index.js';

async function render(t: TestContext, children: ReactNode) {
  const dom = new JSDOM('<main></main>');
  Object.assign(globalThis, {
    window: dom.window,
    document: dom.window.document,
    IS_REACT_ACT_ENVIRONMENT: true,
  });
  const { createRoot } = await import('react-dom/client');
  const container = document.querySelector('main')!;
  const root = createRoot(container);
  t.after(async () => {
    await act(() => root.unmount());
    dom.window.close();
    Reflect.deleteProperty(globalThis, 'window');
    Reflect.deleteProperty(globalThis, 'document');
    Reflect.deleteProperty(globalThis, 'IS_REACT_ACT_ENVIRONMENT');
  });
  await act(() => root.render(<StrictMode><Provider>{children}</Provider></StrictMode>));
  return { container, root };
}

test('React reads coherent snapshots, writes through hooks and releases listeners on unmount', async (t) => {
  const store = openTemporary();
  const count = Key.int32('count', { default: 0 });
  const name = Key.string('name', { default: 'Guest' });
  const counter = atomWithMMKV(count, store);
  const pair = atomWithMMKVSnapshot({ name, count }, store);
  const subscribe = t.mock.method(store, 'subscribe');
  const subscribeKey = t.mock.method(store, 'subscribeKey');
  const accepted: boolean[] = [];

  function Counter() {
    const [value, setCount] = useAtom(counter);
    const snapshot = useAtomValue(pair);
    const reset = useSetAtom(counter);
    return <>
      <button onClick={() => accepted.push(setCount((n) => n + 1))}>{value}</button>
      <button onClick={() => accepted.push(reset(RESET))}>Reset</button>
      <output>{snapshot.name} {snapshot.count}</output>
    </>;
  }

  const { container, root } = await render(t, <Counter />);
  const [increment, reset] = container.querySelectorAll('button');
  const output = container.querySelector('output')!;
  assert.equal(output.textContent, 'Guest 0');
  await act(() => {
    store.withExclusiveLock((s) => {
      s.set(name, 'Ada');
      s.set(count, 4);
    });
  });
  assert.equal(output.textContent, 'Ada 4');
  await act(() => increment!.click());
  assert.equal(store.getInt32('count'), 5);
  assert.equal(output.textContent, 'Ada 5');
  await act(() => reset!.click());
  assert.equal(store.contains(count), false);
  assert.equal(increment!.textContent, '0');
  assert.deepEqual(accepted, [true, true]);

  const cancelSnapshot = t.mock.method(subscribe.mock.calls.at(-1)!.result!, 'cancel');
  const cancelValue = t.mock.method(subscribeKey.mock.calls.at(-1)!.result!, 'cancel');
  await act(() => root.render(null));
  assert.equal(cancelSnapshot.mock.callCount(), 1);
  assert.equal(cancelValue.mock.callCount(), 1);
  store.close();
});

test('atomWithStorage restores the rendered value when a button write is rejected', async (t) => {
  const store = openTemporary();
  store.setString('theme', '"dark"');
  const theme = atomWithStorage('theme', 'light', createMMKVStorage(store));

  function Toggle() {
    const [value, set] = useAtom(theme);
    return <button onClick={() => set((v) => v === 'dark' ? 'light' : 'dark')}>{value}</button>;
  }

  const { container, root } = await render(t, <Toggle />);
  const button = container.querySelector('button')!;
  assert.equal(button.textContent, 'dark');
  await act(() => button.click());
  assert.equal(store.getString('theme'), '"light"');
  await act(() => { store.setString('theme', '"dark"'); });
  assert.equal(button.textContent, 'dark');
  const warn = t.mock.method(console, 'warn', () => {});
  t.mock.method(store, 'setString', () => false);
  await act(() => button.click());
  assert.equal(warn.mock.callCount(), 1);
  assert.equal(button.textContent, 'dark');
  assert.equal(store.getString('theme'), '"dark"');
  await act(() => root.render(null));
  store.close();
});
