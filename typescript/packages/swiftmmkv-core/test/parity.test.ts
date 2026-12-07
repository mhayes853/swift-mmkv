import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import * as rawMod from '../src/raw.js';

const here = path.dirname(fileURLToPath(import.meta.url));
// Works from both src/ and dist-test/test/.
function findRepoRoot(start: string): string {
  let dir = start;
  for (let i = 0; i < 8; i++) {
    const candidate = path.join(dir, 'Sources', 'CSwiftMMKV', 'include', 'swiftmmkv.h');
    if (fs.existsSync(candidate)) {
      return dir;
    }
    dir = path.dirname(dir);
  }
  throw new Error(`Could not locate Sources/CSwiftMMKV/include/swiftmmkv.h from ${start}`);
}

const headerPath = path.join(
  findRepoRoot(here),
  'Sources',
  'CSwiftMMKV',
  'include',
  'swiftmmkv.h',
);
const headerSource = fs.readFileSync(headerPath, 'utf8');

function extractDeclaredFunctions(source: string): string[] {
  // Strip single-line comments so doc comments referencing swiftmmkv_* names aren't matched.
  const withoutComments = source.replace(/\/\/[^\n]*/g, '');
  const names = new Set<string>();
  const re = /\b(swiftmmkv_[a-z0-9_]+)\s*\(/g;
  for (const match of withoutComments.matchAll(re)) {
    const name = match[1];
    if (!name) continue;
    // Skip function pointer typedef names (e.g. `typedef void (*swiftmmkv_change_callback)(`).
    const before = withoutComments.slice(Math.max(0, (match.index ?? 0) - 4), match.index ?? 0);
    if (before.includes('(*')) {
      continue;
    }
    names.add(name);
  }
  return [...names].sort();
}

function extractDefinedConstants(source: string): Map<string, string> {
  const result = new Map<string, string>();
  const re = /^#define\s+(SWIFTMMKV_[A-Z0-9_]+)\s+([^\s/]+)/gm;
  for (const match of source.matchAll(re)) {
    const name = match[1];
    const value = match[2];
    if (name && value && name !== 'SWIFTMMKV_H') {
      result.set(name, value);
    }
  }
  return result;
}

test('SWIFTMMKV_RAW_FUNCTIONS matches every function declared in swiftmmkv.h', () => {
  const headerFunctions = extractDeclaredFunctions(headerSource);
  const tsFunctions: string[] = [...rawMod.SWIFTMMKV_RAW_FUNCTIONS].sort();

  const missingInTs = headerFunctions.filter((fn) => !tsFunctions.includes(fn));
  const extraInTs = tsFunctions.filter((fn) => !headerFunctions.includes(fn));

  assert.deepEqual(
    missingInTs,
    [],
    `Functions declared in swiftmmkv.h but missing from SWIFTMMKV_RAW_FUNCTIONS: ${missingInTs.join(', ')}`,
  );
  assert.deepEqual(
    extraInTs,
    [],
    `Functions in SWIFTMMKV_RAW_FUNCTIONS not found in swiftmmkv.h: ${extraInTs.join(', ')}`,
  );
});

test('raw module exports every SWIFTMMKV_* constant from swiftmmkv.h with matching value', () => {
  const constants = extractDefinedConstants(headerSource);
  assert.ok(constants.size > 0, 'Expected SWIFTMMKV_* constants in swiftmmkv.h');

  for (const [name, rawLit] of constants) {
    assert.ok(name in rawMod, `Missing constant ${name} in swiftmmkv-core/raw`);
    const actual = (rawMod as Record<string, unknown>)[name];
    if (rawLit.endsWith('ULL')) {
      assert.equal(actual, BigInt(rawLit.slice(0, -3)), `Constant ${name} mismatch`);
    } else {
      assert.equal(actual, Number(rawLit), `Constant ${name} mismatch`);
    }
  }
});
