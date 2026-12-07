import type { Subscription } from './changes.js';
import { MMKVDirectory } from './directory.js';
import { MMKVError, throwIfNotOk } from './errors.js';
import { encodeExpiry, type Expiry } from './expiry.js';
import {
  createIntegrityFailureSubscriber,
  createLogController,
  type IntegrityFailure,
  type MMKVLogController,
} from './logging.js';
import {
  assertBackendCompatible,
  SWIFTMMKV_FILE_PROTECTION_COMPLETE_UNTIL_FIRST_USER_AUTHENTICATION,
  SWIFTMMKV_FILE_PROTECTION_NONE,
  SWIFTMMKV_FILE_PROTECTION_UNCHANGED,
  SWIFTMMKV_MODE_MULTI_PROCESS,
  SWIFTMMKV_MODE_SINGLE_PROCESS,
  SWIFTMMKV_RECOVERY_DISCARD,
  SWIFTMMKV_RECOVERY_RECOVER,
  type ConfigurationHandle,
  type SwiftMMKVRaw,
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

export interface OpenOptions {
  readonly directory: string;
  readonly mode: Mode;
  readonly id?: string;
  readonly readOnly?: boolean;
  readonly encryption?: Encryption;
  readonly expectedCapacity?: number;
  readonly recovery?: Recovery;
  readonly fileProtection?: FileProtection;
  readonly compareBeforeSet?: boolean;
  readonly itemSizeLimit?: number;
  readonly defaultExpiry?: Expiry;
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

export interface SwiftMMKVClient {
  readonly raw: SwiftMMKVRaw;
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
  'single-process': SWIFTMMKV_MODE_SINGLE_PROCESS,
  'multi-process': SWIFTMMKV_MODE_MULTI_PROCESS,
};

const RECOVERY_RAW: Record<Recovery, number> = {
  discard: SWIFTMMKV_RECOVERY_DISCARD,
  recover: SWIFTMMKV_RECOVERY_RECOVER,
};

const FILE_PROTECTION_RAW: Record<FileProtection, number> = {
  'complete-until-first-user-authentication':
    SWIFTMMKV_FILE_PROTECTION_COMPLETE_UNTIL_FIRST_USER_AUTHENTICATION,
  none: SWIFTMMKV_FILE_PROTECTION_NONE,
  unchanged: SWIFTMMKV_FILE_PROTECTION_UNCHANGED,
};

function applyOptionalConfig(
  raw: SwiftMMKVRaw,
  config: ConfigurationHandle,
  options: Omit<OpenOptions, 'directory' | 'mode'>,
): void {
  if (options.id !== undefined) raw.swiftmmkv_configuration_set_id(config, options.id);
  if (options.readOnly !== undefined) raw.swiftmmkv_configuration_set_read_only(config, options.readOnly);
  if (options.encryption !== undefined) {
    const { cipher, keyBytes } = encodeEncryption(options.encryption);
    raw.swiftmmkv_configuration_set_encryption(config, cipher, keyBytes);
  }
  if (options.expectedCapacity !== undefined) {
    raw.swiftmmkv_configuration_set_expected_capacity(config, options.expectedCapacity);
  }
  if (options.recovery !== undefined) {
    raw.swiftmmkv_configuration_set_recovery(config, RECOVERY_RAW[options.recovery] ?? -1);
  }
  if (options.fileProtection !== undefined) {
    raw.swiftmmkv_configuration_set_file_protection(
      config,
      FILE_PROTECTION_RAW[options.fileProtection] ?? -1,
    );
  }
  if (options.compareBeforeSet !== undefined) {
    raw.swiftmmkv_configuration_set_compare_before_set(config, options.compareBeforeSet);
  }
  if (options.itemSizeLimit !== undefined) {
    raw.swiftmmkv_configuration_set_item_size_limit(config, options.itemSizeLimit);
  }
  if (options.defaultExpiry !== undefined) {
    raw.swiftmmkv_configuration_set_default_expiry(config, encodeExpiry(raw, options.defaultExpiry));
  }
}

/** Binds the full idiomatic TypeScript API to a `SwiftMMKVRaw` backend and checks ABI version. */
export function createSwiftMMKV(
  raw: SwiftMMKVRaw,
  backendOptions?: ClientBackendOptions,
): SwiftMMKVClient {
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
      const { status, store } = raw.swiftmmkv_store_open(config);
      throwIfNotOk(raw, status);
      if (store === null) throw new MMKVError('open-failed', raw.swiftmmkv_status_message(1));
      return new MMKVStore(raw, store, {
        id: options.id ?? 'mmkv.default',
        directory,
        isReadOnly: options.readOnly ?? false,
        isEncrypted: options.encryption !== undefined && options.encryption.cipher !== 'none',
      });
    } finally {
      raw.swiftmmkv_configuration_destroy(config);
    }
  };

  const open = (options: OpenOptions): MMKVStore =>
    openWithConfig(
      () => ({
        config: raw.swiftmmkv_configuration_create(options.directory, MODE_RAW[options.mode] ?? -1),
        directory: options.directory,
      }),
      options,
    );

  const openTemporary = (options: TemporaryOpenOptions = {}): MMKVStore =>
    openWithConfig(() => {
      const config = raw.swiftmmkv_configuration_create_temporary();
      if (options.mode !== undefined) {
        raw.swiftmmkv_configuration_set_mode(config, MODE_RAW[options.mode] ?? -1);
      }
      return { config, directory: raw.swiftmmkv_configuration_directory(config) };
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
    log: createLogController(raw),
    subscribeToIntegrityFailures: createIntegrityFailureSubscriber(raw),
  };
}
