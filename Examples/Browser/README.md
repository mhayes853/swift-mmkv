# MHKV in a browser

A page with a count that MHKV keeps in the browser's
[origin private file system](https://developer.mozilla.org/en-US/docs/Web/API/File_System_API/Origin_private_file_system)
(OPFS).

```sh
npm install
./build.sh swift-6.3.3-RELEASE_wasm   # an installed Swift SDK for WebAssembly
npm start                             # http://localhost:8080/web/
```

`npx playwright install chromium && npm test` checks in Chromium that the count survives a reload.

- [`Sources/BrowserExample/Counter.swift`](Sources/BrowserExample/Counter.swift) opens a store and
  exports functions to JavaScript.
- [`web/worker.js`](web/worker.js) runs the module, with
  [browser_wasi_shim](https://github.com/bjorn3/browser_wasi_shim) as its WASI host.
- [`web/pool.js`](web/pool.js) is the directory the store is in.

## What to know before copying it

- **The store has to be in a worker.** Its calls are synchronous, and only a dedicated worker can
  read and write OPFS synchronously. On the main thread a store could only be kept in memory, and
  would be gone after a reload.
- **One tab at a time.** A file in OPFS can have one open handle, so a second tab cannot open the
  store until the first one closes. An app that needs more can have one tab hold the store, and the
  others ask it.
- **Files are opened in advance.** Getting a handle is asynchronous, so the worker opens a pool of
  eight before it starts the module. A store uses up to three. Creating a file when the pool is used
  up fails as it does on a full disk.
- **Backups do not work here.** Making a new copy of a store needs a hard link, which the pool does
  not have.
