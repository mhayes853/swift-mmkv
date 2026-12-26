# mhkv-jotai

Use an existing MMKV store with Jotai 2 or 3. The package uses Jotai's vanilla APIs
and works with both [Node](../node-mhkv) and [React Native](../react-native-mhkv).
React is optional.

```sh
npm install mhkv-jotai jotai mhkv-core
```

## JSON storage

Pass the store you opened with your backend to `createMMKVStorage`. One adapter can
serve atoms with different value types.

```ts
import { createStore } from 'jotai/vanilla';
import { atomWithStorage, RESET } from 'jotai/vanilla/utils';
import { createMMKVStorage } from 'mhkv-jotai';

const storage = createMMKVStorage(store);
const theme = atomWithStorage('theme', 'light', storage);
const visits = atomWithStorage('visits', 0, storage, { getOnInit: true });

const ui = createStore();
const stop = ui.sub(theme, () => console.log(ui.get(theme)));
ui.set(theme, 'dark');
ui.set(visits, (n) => n + 1);
ui.set(theme, RESET);
stop();
```

Jotai's `createJSONStorage` serializes values as JSON strings. Missing or malformed
JSON reads as the initial value. Jotai reads storage on mount by default, or at
creation with `getOnInit: true`. Use JSON-compatible values and keep each key's
type consistent across readers. Parsing JSON does not validate its shape.

`atomWithStorage` updates its cache before calling storage. When MMKV rejects a
write or removal, the adapter refreshes mounted atoms from MMKV and logs a warning
with the operation and key, omitting the value. The backend's `log.minimumLevel`
and `log.setHandler` apply. Warnings go to `console.warn` by default.
An unmounted atom may
retain the attempted value until mounted. Functional updates use Jotai's cached
value. For a write result or an atomic update, use a typed atom.

## Typed atoms

```tsx
import { useAtom } from 'jotai';
import { RESET } from 'jotai/utils';
import { Expiry, Key } from 'mhkv-core';
import { atomWithMMKV } from 'mhkv-jotai';

const count = Key.int32('count', { default: 0 });
const counter = atomWithMMKV(count, store);

function Counter() {
  const [value, setCount] = useAtom(counter);
  return <>
    <button onClick={() => {
      const saved = setCount((n) => n + 1, { expiry: Expiry.after(60) });
      if (!saved) console.warn('Could not save count');
    }}>{value}</button>
    <button onClick={() => setCount(RESET)}>Reset</button>
  </>;
}
```

A typed atom uses the key's native representation. Missing keys read as
`undefined` or the key's default. Pass a value, a synchronous updater, or Jotai's
`RESET`. An updater reads the latest value and writes under one exclusive lock.
The setter returns the boolean from MMKV, including `false` when a reset removes
nothing. A rejected write never publishes the attempted value.

[Zod](../mhkv-zod), [Valibot](../mhkv-valibot) and [Effect](../mhkv-effect) keys
work the same way, including individual fields. Coding failures throw
`KeyCodingError`. To observe a failed read and recover on a later write, pass
`{ errors: 'result' }`. Coded reads then return a `KeyResult`, while plain keys
keep their usual types. Writes and the read inside an updater still throw on
coding failures. A direct replacement or reset can repair an unreadable value.

## Consistent snapshots

```ts
import { Key } from 'mhkv-core';
import { atomWithMMKVSnapshot } from 'mhkv-jotai';

const profile = atomWithMMKVSnapshot({
  locale: Key.string('locale', { default: 'en' }),
  nickname: Key.string('nickname'),
  user: Key.json<{ id: number }>('user'),
}, store, { errors: 'result' });
```

Read this atom with `useAtomValue(profile)` or `ui.get(profile)`. One subscription
per mounted Jotai store watches the selected keys and whole-store changes.
Each relevant batch refreshes the selection together under a single outer lock.
Here `locale` is a string, `nickname` may be missing, and only `user` carries a
result. Omit the option to throw on a failed decode.

## Lifetime

Create atoms once and reuse them. Jotai subscribes on mount and cancels on the
last unmount. A vanilla `ui.get` alone can return a cached value after an external
write. Keep a `ui.sub` active for live updates. React hooks manage that subscription
for you. Reads on a closed store see missing values or defaults. You own the
store and close it when done.
