import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import {
  loadNodeBackend,
  raw,
  SWIFTMMKV_ABI_VERSION,
  SWIFTMMKV_RAW_FUNCTIONS,
} from '../src/index.js';

const here = path.dirname(fileURLToPath(import.meta.url));

function findHeaderPath(): string {
  let dir = here;
  for (let i = 0; i < 8; i++) {
    const candidate = path.join(dir, 'Sources', 'CSwiftMMKV', 'include', 'swiftmmkv.h');
    if (fs.existsSync(candidate)) {
      return candidate;
    }
    dir = path.dirname(dir);
  }
  // Fallback to packaged header in lib/swiftmmkv.h (when running outside repo checkout).
  let pkg = here;
  for (let i = 0; i < 6; i++) {
    const candidate = path.join(pkg, 'lib', 'swiftmmkv.h');
    if (fs.existsSync(candidate)) {
      return candidate;
    }
    pkg = path.dirname(pkg);
  }
  throw new Error('Could not locate swiftmmkv.h');
}

test('node raw layer wraps every function declared in swiftmmkv.h', () => {
  const source = fs.readFileSync(findHeaderPath(), 'utf8').replace(/\/\/[^\n]*/g, '');
  const declared = new Set<string>();
  for (const match of source.matchAll(/\b(swiftmmkv_[a-z0-9_]+)\s*\(/g)) {
    const name = match[1];
    if (!name) continue;
    const before = source.slice(Math.max(0, (match.index ?? 0) - 4), match.index ?? 0);
    if (before.includes('(*')) continue;
    declared.add(name);
  }

  assert.equal(raw.swiftmmkv_abi_version(), SWIFTMMKV_ABI_VERSION);
  for (const name of declared) {
    assert.equal(
      typeof (raw as unknown as Record<string, unknown>)[name],
      'function',
      `node-swiftmmkv raw layer is missing ${name}`,
    );
  }
  for (const name of SWIFTMMKV_RAW_FUNCTIONS) {
    assert.ok(declared.has(name), `Extra function in SWIFTMMKV_RAW_FUNCTIONS: ${name}`);
  }
});

test('raw swiftmmkv_store_with_exclusive_lock catches and rethrows JS exceptions', () => {
  const cfg = raw.swiftmmkv_configuration_create_temporary();
  const opened = raw.swiftmmkv_store_open(cfg);
  raw.swiftmmkv_configuration_destroy(cfg);
  assert.equal(opened.status, 0);
  assert.ok(opened.store);

  try {
    assert.throws(() => {
      raw.swiftmmkv_store_with_exclusive_lock(opened.store!, () => {
        throw new Error('raw-lock-boom');
      });
    }, /raw-lock-boom/);
  } finally {
    raw.swiftmmkv_store_close(opened.store!);
    raw.swiftmmkv_store_destroy(opened.store!);
  }
});

test('loadNodeBackend refuses to load a library with mismatched ABI version', (t) => {
  const cc = process.env.CC || (process.platform === 'darwin' ? 'clang' : 'cc');
  try {
    execFileSync(cc, ['--version'], { stdio: 'ignore' });
  } catch {
    t.skip(`No C compiler (${cc}) available in this runtime-only environment`);
    return;
  }
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'swiftmmkv-abi-'));
  try {
    const cFile = path.join(tmpDir, 'bad_abi.c');
    const libFile = path.join(
      tmpDir,
      process.platform === 'darwin' ? 'libbad.dylib' : 'libbad.so',
    );
    fs.writeFileSync(
      cFile,
      '#include <stdint.h>\nuint32_t swiftmmkv_abi_version(void) { return 999999U; }\n',
    );
    const flags =
      process.platform === 'darwin'
        ? ['-dynamiclib', cFile, '-o', libFile]
        : ['-shared', '-fPIC', cFile, '-o', libFile];
    execFileSync(cc, flags, { stdio: 'inherit' });

    assert.throws(() => loadNodeBackend({ libraryPath: libFile }), /ABI version mismatch/);
  } finally {
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
});
