import type { Subscription } from './changes/subscription.js';
import { MMKVDirectory } from './directory.js';
import { MMKVError, throwIfNotOk } from './errors.js';
import { encodeExpiry, type Expiry } from './expiry.js';
import {
  createIntegrityFailureSubscriber,
  logControllerFor,
  type IntegrityFailure,
  type MMKVLogController,
} from './logging.js';
import {
  assertBackendCompatible,
  MHKV_EXTERNAL_CHANGES_DEFAULT,
  MHKV_FILE_PROTECTION_COMPLETE_UNTIL_FIRST_USER_AUTHENTICATION,
  MHKV_FILE_PROTECTION_NONE,
  MHKV_FILE_PROTECTION_UNCHANGED,
  MHKV_MODE_MULTI_PROCESS,
  MHKV_MODE_SINGLE_PROCESS,
  MHKV_RECOVERY_DISCARD,
  MHKV_RECOVERY_RECOVER,
  type ConfigurationHandle,
  type MHKVRaw,
  type RawExternalChanges,
} from './raw.js';
import { encodeEncryption, MMKVStore, type Encryption } from './store.js';

export const Mode = {
  SINGLE_PROCESS: 'single-process',
  MULTI_PROCESS: 'multi-process',
} as const;
export type Mode = (typeof Mode)[keyof typeof Mode];

export type Recovery = 'discard' | 'recover';

export type FileProtection =
  | 'complete-until-first-user-authentication'
  | 'none'
  | 'unchanged';

/**
 * How a multi-process store watches for changes made by another process, or another copy of MMKV in
 * this one, while it has a listener. A single-process store ignores it.
 *
 * - `'default'`: notifications between processes that use this library, and polling every 250 ms for
 *   other writers.
 * - `'notifications-only'`: notifications, with no polling.
 * - `{ pollingEveryMs }`: polling at an interval, which is at least 1 ms, together with
 *   notifications unless `notifications` is `false`.
 * - `'manual'`: only on reads, writes, and `MMKVStore.checkForExternalChanges()`.
 */
export type ExternalChanges =
  | 'default'
  | 'notifications-only'
  | 'manual'
  | { readonly pollingEveryMs: number; readonly notifications?: boolean };

/**
 * When a store reclaims the space left by overwritten or removed values. Every store does so when a
 * write runs out of room.
 *
 * - `'on-demand'`: only then.
 * - `'opportunistic'`: also once a nearly full store has been idle for 500 ms.
 * - `{ opportunisticAfterMs }`: the same, after another interval, which is at least 1 ms.
 *
 * Reads and writes that arrive while an idle store is rewritten wait for it, so this can move stalls
 * out of a burst of writes, at the cost of more disk writes. A read-only or multi-process store
 * ignores it, and the first open of a store selects its policy.
 */
export type Compaction =
  | 'on-demand'
  | 'opportunistic'
  | { readonly opportunisticAfterMs: number };

export interface OpenOptions {
  readonly directory: string;
  readonly mode: Mode;
  readonly id?: string;
  readonly readOnly?: boolean;
  readonly encryption?: Encryption;
  readonly expectedCapacity?: number;
  /** Defaults to `'on-demand'`. */
  readonly compaction?: Compaction;
  readonly recovery?: Recovery;
  readonly fileProtection?: FileProtection;
  readonly compareBeforeSet?: boolean;
  readonly itemSizeLimit?: number;
  readonly defaultExpiry?: Expiry;
  /** Defaults to `'default'`. */
  readonly externalChanges?: ExternalChanges;
}

export type TemporaryOpenOptions = Omit<OpenOptions, 'directory' | 'mode'> & {
  readonly mode?: Mode;
};

/** `react-native-mmkv` v4 compatible configuration accepted by `createMMKV()`. */
export interface MMKVConfiguration extends Omit<OpenOptions, 'directory' | 'mode'> {
  readonly path?: string;
  readonly encryptionKey?: string;
  readonly mode?: Mode;
}

export interface ClientBackendOptions {
  /** Platform default directory used by `createMMKV()`/`existsMMKV()`/`deleteMMKV()` when `path` is omitted. */
  readonly defaultDirectory?: () => string;
}

export interface MHKVClient {
  readonly raw: MHKVRaw;
  open(options: OpenOptions): MMKVStore;
  openTemporary(options?: TemporaryOpenOptions): MMKVStore;
  createMMKV(configuration?: MMKVConfiguration): MMKVStore;
  existsMMKV(id: string, path?: string): boolean;
  deleteMMKV(id: string, path?: string): boolean;
  directory(path: string): MMKVDirectory;
  readonly log: MMKVLogController;
  subscribeToIntegrityFailures(listener: (failure: IntegrityFailure) => void): Subscription;
}

const MODE_RAW: Record<Mode, number> = {
  'single-process': MHKV_MODE_SINGLE_PROCESS,
  'multi-process': MHKV_MODE_MULTI_PROCESS,
};

const RECOVERY_RAW: Record<Recovery, number> = {
  discard: MHKV_RECOVERY_DISCARD,
  recover: MHKV_RECOVERY_RECOVER,
};

const FILE_PROTECTION_RAW: Record<FileProtection, number> = {
  'complete-until-first-user-authentication':
    MHKV_FILE_PROTECTION_COMPLETE_UNTIL_FIRST_USER_AUTHENTICATION,
  none: MHKV_FILE_PROTECTION_NONE,
  unchanged: MHKV_FILE_PROTECTION_UNCHANGED,
};

/** An interval in seconds, or `NaN` for what is not a number, which fails the open. */
const intervalSeconds = (milliseconds: unknown): number =>
  typeof milliseconds === 'number' ? milliseconds / 1000 : NaN;

function encodeExternalChanges(raw: MHKVRaw, externalChanges: ExternalChanges): RawExternalChanges {
  switch (externalChanges) {
    case 'default':
      return MHKV_EXTERNAL_CHANGES_DEFAULT;
    case 'notifications-only':
      return raw.mhkv_external_changes_notifications_only();
    case 'manual':
      return raw.mhkv_external_changes_manual();
    default:
      return raw.mhkv_external_changes_polling(
        intervalSeconds(externalChanges?.pollingEveryMs),
        externalChanges?.notifications ?? true,
      );
  }
}

function applyOptionalConfig(
  raw: MHKVRaw,
  config: ConfigurationHandle,
  options: Omit<OpenOptions, 'directory' | 'mode'>,
): void {
  if (options.id !== undefined) raw.mhkv_configuration_set_id(config, options.id);
  if (options.readOnly !== undefined) raw.mhkv_configuration_set_read_only(config, options.readOnly);
  if (options.encryption !== undefined) {
    const { cipher, keyBytes } = encodeEncryption(options.encryption);
    raw.mhkv_configuration_set_encryption(config, cipher, keyBytes);
  }
  if (options.expectedCapacity !== undefined) {
    raw.mhkv_configuration_set_expected_capacity(config, options.expectedCapacity);
  }
  if (options.compaction !== undefined && options.compaction !== 'on-demand') {
    raw.mhkv_configuration_set_opportunistic_compaction(
      config,
      options.compaction === 'opportunistic'
        ? 0.5
        : intervalSeconds(options.compaction?.opportunisticAfterMs),
    );
  }
  if (options.recovery !== undefined) {
    raw.mhkv_configuration_set_recovery(config, RECOVERY_RAW[options.recovery] ?? -1);
  }
  if (options.fileProtection !== undefined) {
    raw.mhkv_configuration_set_file_protection(
      config,
      FILE_PROTECTION_RAW[options.fileProtection] ?? -1,
    );
  }
  if (options.compareBeforeSet !== undefined) {
    raw.mhkv_configuration_set_compare_before_set(config, options.compareBeforeSet);
  }
  if (options.itemSizeLimit !== undefined) {
    raw.mhkv_configuration_set_item_size_limit(config, options.itemSizeLimit);
  }
  if (options.defaultExpiry !== undefined) {
    raw.mhkv_configuration_set_default_expiry(config, encodeExpiry(raw, options.defaultExpiry));
  }
  if (options.externalChanges !== undefined) {
    raw.mhkv_configuration_set_external_changes(
      config,
      encodeExternalChanges(raw, options.externalChanges),
    );
  }
}

/** Binds the full idiomatic TypeScript API to a `MHKVRaw` backend and checks ABI version. */
export function createMHKV(
  raw: MHKVRaw,
  backendOptions?: ClientBackendOptions,
): MHKVClient {
  assertBackendCompatible(raw);

  const resolveDefaultDir = (explicitPath: string | undefined): string => {
    if (explicitPath !== undefined) return explicitPath;
    if (backendOptions?.defaultDirectory) return backendOptions.defaultDirectory();
    throw new MMKVError(
      'invalid-argument',
      'No directory path provided and this backend has no default directory; pass `path` (or use open({ directory, mode }))',
    );
  };

  const openWithConfig = (
    createConfig: () => { config: ConfigurationHandle; directory: string },
    options: Omit<OpenOptions, 'directory' | 'mode'>,
  ): MMKVStore => {
    const { config, directory } = createConfig();
    try {
      applyOptionalConfig(raw, config, options);
      const { status, store } = raw.mhkv_store_open(config);
      throwIfNotOk(raw, status);
      if (store === null) throw new MMKVError('open-failed', raw.mhkv_status_message(1));
      return new MMKVStore(raw, store, {
        id: options.id ?? 'mmkv.default',
        directory,
        isReadOnly: options.readOnly ?? false,
        isEncrypted: options.encryption !== undefined && options.encryption.cipher !== 'none',
      });
    } finally {
      raw.mhkv_configuration_destroy(config);
    }
  };

  const open = (options: OpenOptions): MMKVStore =>
    openWithConfig(
      () => ({
        config: raw.mhkv_configuration_create(options.directory, MODE_RAW[options.mode] ?? -1),
        directory: options.directory,
      }),
      options,
    );

  const openTemporary = (options: TemporaryOpenOptions = {}): MMKVStore =>
    openWithConfig(() => {
      const config = raw.mhkv_configuration_create_temporary();
      if (options.mode !== undefined) {
        raw.mhkv_configuration_set_mode(config, MODE_RAW[options.mode] ?? -1);
      }
      return { config, directory: raw.mhkv_configuration_directory(config) };
    }, options);

  const createMMKV = (configuration?: MMKVConfiguration): MMKVStore => {
    const encryption: Encryption | undefined =
      configuration?.encryption ??
      (configuration?.encryptionKey !== undefined
        ? { cipher: 'aes128', key: configuration.encryptionKey }
        : undefined);
    return open({
      ...configuration,
      directory: resolveDefaultDir(configuration?.path),
      mode: configuration?.mode ?? Mode.SINGLE_PROCESS,
      encryption,
    });
  };

  const directory = (path: string): MMKVDirectory => new MMKVDirectory(raw, path);

  return {
    raw,
    open,
    openTemporary,
    createMMKV,
    existsMMKV: (id, path) => directory(resolveDefaultDir(path)).containsStore(id),
    deleteMMKV: (id, path) => directory(resolveDefaultDir(path)).removeStore(id),
    directory,
    log: logControllerFor(raw),
    subscribeToIntegrityFailures: createIntegrityFailureSubscriber(raw),
  };
}
