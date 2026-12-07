import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { SWIFTMMKV_RAW_FUNCTIONS } from 'swiftmmkv-core/raw';

const here = path.dirname(fileURLToPath(import.meta.url));

function findRepoRoot(start: string): string {
  let dir = start;
  for (let i = 0; i < 8; i++) {
    if (fs.existsSync(path.join(dir, 'Sources', 'CSwiftMMKV', 'include', 'swiftmmkv.h'))) {
      return dir;
    }
    dir = path.dirname(dir);
  }
  throw new Error(`Could not locate repo root from ${start}`);
}

const repoRoot = findRepoRoot(here);
const headerPath = path.join(repoRoot, 'Sources', 'CSwiftMMKV', 'include', 'swiftmmkv.h');
const hostObjectPath = path.join(
  repoRoot,
  'typescript',
  'packages',
  'react-native-swiftmmkv',
  'cpp',
  'SwiftMMKVHostObject.cpp',
);

test('C++ JSI HostObject registers every function declared in swiftmmkv.h', () => {
  const headerSource = fs.readFileSync(headerPath, 'utf8').replace(/\/\/[^\n]*/g, '');
  const declared = new Set<string>();
  for (const match of headerSource.matchAll(/\b(swiftmmkv_[a-z0-9_]+)\s*\(/g)) {
    const name = match[1];
    if (!name) continue;
    const before = headerSource.slice(Math.max(0, (match.index ?? 0) - 4), match.index ?? 0);
    if (before.includes('(*')) continue;
    declared.add(name);
  }

  const cppSource = fs.readFileSync(hostObjectPath, 'utf8');
  const registered = new Set<string>();
  for (const match of cppSource.matchAll(
    /add(?:Store(?:Op|Set|Get))?(?:<[^>]+>)?\(\s*"(swiftmmkv_[a-z0-9_]+)"/g,
  )) {
    if (match[1]) registered.add(match[1]);
  }

  const missing = [...declared].filter((fn) => !registered.has(fn)).sort();
  const extra = [...registered].filter((fn) => !declared.has(fn)).sort();

  assert.deepEqual(
    missing,
    [],
    `Functions declared in swiftmmkv.h missing from SwiftMMKVHostObject.cpp: ${missing.join(', ')}`,
  );
  assert.deepEqual(
    extra,
    [],
    `Extra functions registered in SwiftMMKVHostObject.cpp: ${extra.join(', ')}`,
  );
  assert.equal(registered.size, SWIFTMMKV_RAW_FUNCTIONS.length);
});

test('C++ JSI HostObject verifies swiftmmkv_abi_version() on install', () => {
  const cppSource = fs.readFileSync(hostObjectPath, 'utf8');
  assert.match(cppSource, /swiftmmkv_abi_version\(\)/);
  assert.match(cppSource, /SWIFTMMKV_ABI_VERSION/);
});

test('C++ JSI HostObject compiles cleanly against React Native JSI headers and swiftmmkv.h', () => {
  const rnReactCommon = path.join(repoRoot, 'typescript', 'node_modules', 'react-native', 'ReactCommon');
  if (!fs.existsSync(path.join(rnReactCommon, 'jsi', 'jsi', 'jsi.h'))) {
    return;
  }
  const cxx = process.env.CXX || (process.platform === 'darwin' ? 'clang++' : 'c++');
  execFileSync(
    cxx,
    [
      '-std=c++20',
      '-Wall',
      '-Wextra',
      '-Werror',
      '-fsyntax-only',
      `-I${path.join(repoRoot, 'Sources', 'CSwiftMMKV', 'include')}`,
      `-I${path.dirname(hostObjectPath)}`,
      `-I${rnReactCommon}`,
      `-I${path.join(rnReactCommon, 'jsi')}`,
      `-I${path.join(rnReactCommon, 'callinvoker')}`,
      hostObjectPath,
    ],
    { stdio: 'inherit' },
  );
});
