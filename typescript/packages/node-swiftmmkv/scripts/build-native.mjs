import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const pkgRoot = path.resolve(here, '..');
const repoRoot = path.resolve(pkgRoot, '..', '..', '..');
const libDir = path.join(pkgRoot, 'lib');
const buildDir = path.join(pkgRoot, 'native', 'build');
const addonSource = path.join(pkgRoot, 'native', 'swiftmmkv_napi.c');
const addonOutput = path.join(buildDir, 'swiftmmkv.node');

const isDarwin = process.platform === 'darwin';
const isLinux = process.platform === 'linux';
if (!isDarwin && !isLinux) {
  throw new Error(`Unsupported platform for node-swiftmmkv: ${process.platform}`);
}

const libName = isDarwin ? 'libswiftmmkv.dylib' : 'libswiftmmkv.so';

function ensureCLibrary() {
  const prebuiltDir = process.env.SWIFTMMKV_LIB_DIR;
  fs.mkdirSync(libDir, { recursive: true });

  if (prebuiltDir) {
    const srcLib = path.join(prebuiltDir, libName);
    const srcHeader = path.join(prebuiltDir, 'swiftmmkv.h');
    if (!fs.existsSync(srcLib) || !fs.existsSync(srcHeader)) {
      throw new Error(
        `SWIFTMMKV_LIB_DIR (${prebuiltDir}) must contain both ${libName} and swiftmmkv.h`,
      );
    }
    fs.copyFileSync(srcLib, path.join(libDir, libName));
    fs.copyFileSync(srcHeader, path.join(libDir, 'swiftmmkv.h'));
    return;
  }

  const buildScript = path.join(repoRoot, 'Scripts', 'build-c-library.sh');
  if (!fs.existsSync(buildScript)) {
    const existingLib = path.join(libDir, libName);
    const existingHeader = path.join(libDir, 'swiftmmkv.h');
    if (fs.existsSync(existingLib) && fs.existsSync(existingHeader)) {
      return;
    }
    throw new Error(
      `Cannot find ${buildScript} and no prebuilt library exists in ${libDir}. Set SWIFTMMKV_LIB_DIR to a directory with ${libName} and swiftmmkv.h.`,
    );
  }

  execFileSync('bash', [buildScript, '--output', libDir], {
    cwd: repoRoot,
    stdio: 'inherit',
  });
}

function findNodeIncludeDir() {
  if (process.env.NODE_INCLUDE_DIR) {
    return process.env.NODE_INCLUDE_DIR;
  }
  const realExec = fs.realpathSync(process.execPath);
  const candidates = [
    path.resolve(path.dirname(realExec), '..', 'include', 'node'),
    path.resolve(path.dirname(process.execPath), '..', 'include', 'node'),
    '/usr/include/node',
    '/usr/local/include/node',
  ];
  for (const dir of candidates) {
    if (fs.existsSync(path.join(dir, 'node_api.h'))) {
      return dir;
    }
  }
  throw new Error(
    `Could not locate node_api.h (searched: ${candidates.join(', ')}). Set NODE_INCLUDE_DIR.`,
  );
}

function compileAddon() {
  fs.mkdirSync(buildDir, { recursive: true });
  const nodeInclude = findNodeIncludeDir();
  const cc = process.env.CC || (isDarwin ? 'clang' : 'cc');

  const args = [
    '-std=c11',
    '-O2',
    '-fPIC',
    '-Wall',
    '-Wextra',
    '-Werror',
    '-DNAPI_VERSION=8',
    `-I${nodeInclude}`,
    `-I${libDir}`,
    addonSource,
    '-o',
    addonOutput,
  ];

  if (isDarwin) {
    args.push('-bundle', '-undefined', 'dynamic_lookup', '-pthread');
  } else {
    args.push('-shared', '-pthread', '-ldl');
  }

  execFileSync(cc, args, { stdio: 'inherit' });
}

ensureCLibrary();
compileAddon();
