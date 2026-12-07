import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { Worker } from 'node:worker_threads';
import { Key, Mode, open, openTemporary } from '../src/index.js';

const here = path.dirname(fileURLToPath(import.meta.url));
const indexUrl = new URL('../src/index.js', import.meta.url).href;

function makeTempDir(prefix = 'swiftmmkv-mt-'): string {
  return fs.mkdtempSync(path.join(os.tmpdir(), prefix));
}

test('two handles on the same files share changes and listeners', () => {
  const dir = makeTempDir();
  try {
    using h1 = open({ directory: dir, mode: Mode.SINGLE_PROCESS, id: 'shared' });
    using h2 = open({ directory: dir, mode: Mode.SINGLE_PROCESS, id: 'shared' });

    const seen: { keys: readonly string[]; value: string | undefined }[] = [];
    using sub = h1.subscribe((batch) => {
      seen.push({ keys: batch.keys, value: batch.getString('greeting') });
    });

    h2.setString('greeting', 'hello from handle 2');
    assert.equal(h1.getString('greeting'), 'hello from handle 2');
    assert.deepEqual(seen, [{ keys: ['greeting'], value: 'hello from handle 2' }]);

    sub.cancel();
    sub.cancel(); // idempotent
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('subscription cancelled during callback and store closed while listeners attached', async () => {
  using store = openTemporary();
  let calls = 0;

  const sub = store.subscribe(() => {
    calls += 1;
    sub.cancel();
  });

  store.setString('a', '1');
  store.setString('b', '2');
  assert.equal(calls, 1);

  // Close store while callback listener and AsyncIterable are attached.
  const externalEvents: boolean[] = [];
  const sub2 = store.subscribe((b) => externalEvents.push(b.isExternal));

  const iter = store.changes()[Symbol.asyncIterator]();
  const valIter = store.values(Key.string('k', { default: 'def' }))[Symbol.asyncIterator]();
  const initial = await valIter.next();
  assert.deepEqual(initial, { done: false, value: 'def' });

  store.close();
  assert.deepEqual(externalEvents, [true]);

  const closeBatch = await iter.next();
  assert.equal(closeBatch.done, false);
  assert.equal(closeBatch.value.isExternal, true);
  assert.equal((await iter.next()).done, true);
  assert.equal((await valIter.next()).done, true);

  sub2.cancel();
});

test('concurrent worker_threads access and cross-thread change callbacks', async () => {
  const dir = makeTempDir('swiftmmkv-workers-');
  try {
    using mainStore = open({ directory: dir, mode: Mode.MULTI_PROCESS, id: 'mt' });
    const receivedFromWorkers = new Set<string>();

    const allHeard = new Promise<void>((resolve, reject) => {
      const timeout = setTimeout(
        () => reject(new Error(`Timed out waiting for worker changes; got ${receivedFromWorkers.size}`)),
        10_000,
      );
      const sub = mainStore.subscribe((batch) => {
        for (const k of batch.keys) {
          receivedFromWorkers.add(k);
        }
        if (receivedFromWorkers.size >= 40) {
          clearTimeout(timeout);
          sub.cancel();
          resolve();
        }
      });
    });

    const workerScript = `
      import { workerData, parentPort } from 'node:worker_threads';
      import { open, Mode } from ${JSON.stringify(indexUrl)};

      const { dir, workerId, count } = workerData;
      const store = open({ directory: dir, mode: Mode.MULTI_PROCESS, id: 'mt' });
      for (let i = 0; i < count; i++) {
        store.setInt32(\`w\${workerId}.k\${i}\`, workerId * 1000 + i);
        store.withExclusiveLock((s) => {
          const cur = s.getInt32('shared_counter') ?? 0;
          s.setInt32('shared_counter', cur + 1);
        });
      }
      parentPort.postMessage('done');
    `;

    const workerCount = 4;
    const perWorker = 10;
    const workers = Array.from({ length: workerCount }, (_, workerId) => {
      return new Promise<void>((resolve, reject) => {
        const w = new Worker(workerScript, {
          eval: true,
          workerData: { dir, workerId, count: perWorker },
        });
        w.on('error', reject);
        w.on('exit', (code) => {
          if (code === 0) resolve();
          else reject(new Error(`Worker ${workerId} exited with code ${code}`));
        });
      });
    });

    await Promise.all([...workers, allHeard]);

    // Every atomic increment across all 4 threads must be accounted for without lost updates.
    assert.equal(mainStore.getInt32('shared_counter'), workerCount * perWorker);
    for (let w = 0; w < workerCount; w++) {
      for (let i = 0; i < perWorker; i++) {
        assert.equal(mainStore.getInt32(`w${w}.k${i}`), w * 1000 + i);
      }
    }
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

// Silence unused import warning for `here`.
void here;
