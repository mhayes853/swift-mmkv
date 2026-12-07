import { createRequire } from 'node:module';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { assertBackendCompatible, type SwiftMMKVRaw } from 'swiftmmkv-core/raw';

export * from 'swiftmmkv-core/raw';

export interface NodeBackendOptions {
  /** Override path to `libswiftmmkv.so` / `libswiftmmkv.dylib`. */
  readonly libraryPath?: string;
}

interface NativeAddon {
  loadLibrary(libraryPath: string): SwiftMMKVRaw;
}

const here = path.dirname(fileURLToPath(import.meta.url));
const require = createRequire(import.meta.url);

function findPackageRoot(start: string): string {
  let dir = start;
  for (let i = 0; i < 6; i++) {
    if (fs.existsSync(path.join(dir, 'package.json'))) {
      return dir;
    }
    dir = path.dirname(dir);
  }
  return path.resolve(start, '..');
}

const pkgRoot = findPackageRoot(here);

function defaultLibraryPath(): string {
  const libName = process.platform === 'darwin' ? 'libswiftmmkv.dylib' : 'libswiftmmkv.so';
  const envDir = process.env.SWIFTMMKV_LIB_DIR;
  if (envDir) {
    return path.join(envDir, libName);
  }
  return path.join(pkgRoot, 'lib', libName);
}

let cachedAddon: NativeAddon | null = null;

function getAddon(): NativeAddon {
  if (cachedAddon === null) {
    const addonPath = path.join(pkgRoot, 'native', 'build', 'swiftmmkv.node');
    cachedAddon = require(addonPath) as NativeAddon;
  }
  return cachedAddon;
}

/** Loads the Node-API raw backend against `libswiftmmkv.{so,dylib}` and verifies ABI version. */
export function loadNodeBackend(options?: NodeBackendOptions): SwiftMMKVRaw {
  const libPath = options?.libraryPath ?? defaultLibraryPath();
  const raw = getAddon().loadLibrary(libPath);
  assertBackendCompatible(raw);
  return raw;
}
