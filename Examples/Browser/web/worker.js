import { ConsoleStdout, WASI } from "../node_modules/@bjorn3/browser_wasi_shim/dist/index.js";
import { openPool } from "./pool.js";

async function start() {
  const wasi = new WASI(
    [],
    [],
    [
      ConsoleStdout.lineBuffered(() => {}),
      ConsoleStdout.lineBuffered(console.log),
      ConsoleStdout.lineBuffered(console.error),
      await openPool("mhkv-example", "/mmkv", 8),
    ],
    { debug: false },
  );
  const { instance } = await WebAssembly.instantiateStreaming(
    fetch(new URL("BrowserExample.wasm", import.meta.url)),
    { wasi_snapshot_preview1: wasi.wasiImport },
  );
  wasi.initialize(instance);
  if (!instance.exports.open()) throw new Error("The store could not be opened.");
  return instance.exports;
}

const started = start();

/** Adds `data` to the count, and answers with the count or with what went wrong. */
self.onmessage = async ({ data }) => {
  try {
    const { increment, count } = await started;
    if (!increment(data)) throw new Error("The store could not be written to.");
    self.postMessage({ count: count() });
  } catch (error) {
    self.postMessage({ error: `${error.name}: ${error.message}` });
  }
};
