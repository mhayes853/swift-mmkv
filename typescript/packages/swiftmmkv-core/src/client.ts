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
export interface MMKVConfiguration {
  readonly id?: string;
  readonly path?: string;
  readonly encryptionKey?: string;
  readonly mode?: Mode;
  readonly readOnly?: boolean;
  readonly encryption?: Encryption;
  readonly expectedCapacity?: number;
  readonly recovery?: Recovery;
  readonly fileProtection?: FileProtection;
  readonly compareBeforeSet?: boolean;
  readonly itemSizeLimit?: number;
  readonly defaultExpiry?: Expiry;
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

function encodeMode(mode: Mode): number {
  switch (mode) {
    case 'single-process':
      return SWIFTMMKV_MODE_SINGLE_PROCESS;
    case 'multi-process':
      return SWIFTMMKV_MODE_MULTI_PROCESS;
    default:
      // Let C reject unknown values with SWIFTMMKV_INVALID_ARGUMENT.
      return -1;
  }
}

function encodeRecovery(recovery: Recovery): number {
  switch (recovery) {
    case 'discard':
      return SWIFTMMKV_RECOVERY_DISCARD;
    case 'recover':
      return SWIFTMMKV_RECOVERY_RECOVER;
    default:
      return -1;
  }
}

function encodeFileProtection(protection: FileProtection): number {
  switch (protection) {
    case 'complete-until-first-user-authentication':
      return SWIFTMMKV_FILE_PROTECTION_COMPLETE_UNTIL_FIRST_USER_AUTHENTICATION;
    case 'none':
      return SWIFTMMKV_FILE_PROTECTION_NONE;
    case 'unchanged':
      return SWIFTMMKV_FILE_PROTECTION_UNCHANGED;
    default:
      return -1;
  }
}

function applyOptionalConfig(
  raw: SwiftMMKVRaw,
  config: ConfigurationHandle,
  options: Omit<OpenOptions, 'directory' | 'mode'>,
): void {
  if (options.id !== undefined) {
    raw.swiftmmkv_configuration_set_id(config, options.id);
  }
  if (options.readOnly !== undefined) {
    raw.swiftmmkv_configuration_set_read_only(config, options.readOnly);
  }
  if (options.encryption !== undefined) {
    const { cipher, keyBytes } = encodeEncryption(options.encryption);
    raw.swiftmmkv_configuration_set_encryption(config, cipher, keyBytes);
  }
  if (options.expectedCapacity !== undefined) {
    raw.swiftmmkv_configuration_set_expected_capacity(config, options.expectedCapacity);
  }
  if (options.recovery !== undefined) {
    raw.swiftmmkv_configuration_set_recovery(config, encodeRecovery(options.recovery));
  }
  if (options.fileProtection !== undefined) {
    raw.swiftmmkv_configuration_set_file_protection(
      config,
      encodeFileProtection(options.fileProtection),
    );
  }
  if (options.compareBeforeSet !== undefined) {
    raw.swiftmmkv_configuration_set_compare_before_set(config, options.compareBeforeSet);
  }
  if (options.itemSizeLimit !== undefined) {
    raw.swiftmmkv_configuration_set_item_size_limit(config, options.itemSizeLimit);
  }
  if (options.defaultExpiry !== undefined) {
    raw.swiftmmkv_configuration_set_default_expiry(
      config,
      encodeExpiry(raw, options.defaultExpiry),
    );
  }
}

/**
 * Binds the full idiomatic TypeScript API to a `SwiftMMKVRaw` backend.
 * Verifies ABI compatibility immediately.
 */
export function createSwiftMMKV(
  raw: SwiftMMKVRaw,
  backendOptions?: ClientBackendOptions,
): SwiftMMKVClient {
  assertBackendCompatible(raw);

  const log = createLogController(raw);
  const subscribeToIntegrityFailures = createIntegrityFailureSubscriber(raw);

  const resolveDefaultDir = (explicitPath: string | undefined): string => {
    if (explicitPath !== undefined) {
      return explicitPath;
    }
    if (backendOptions?.defaultDirectory) {
      return backendOptions.defaultDirectory();
    }
    throw new MMKVError(
      'invalid-argument',
      'No directory path provided and this backend has no default directory; pass `path` (or use open({ directory, mode }))',
    );
  };

  const openFromConfig = (
    config: ConfigurationHandle,
    metadata: { id: string; directory: string; isReadOnly: boolean; isEncrypted: boolean },
  ): MMKVStore => {
    try {
      const { status, store } = raw.swiftmmkv_store_open(config);
      throwIfNotOk(raw, status);
      if (store === null) {
        throw new MMKVError('open-failed', raw.swiftmmkv_status_message(1));
      }
      return new MMKVStore(raw, store, metadata);
    } finally {
      raw.swiftmmkv_configuration_destroy(config);
    }
  };

  const open = (options: OpenOptions): MMKVStore => {
    const config = raw.swiftmmkv_configuration_create(options.directory, encodeMode(options.mode));
    try {
      applyOptionalConfig(raw, config, options);
    } catch (err) {
      raw.swiftmmkv_configuration_destroy(config);
      throw err;
    }
    return openFromConfig(config, {
      id: options.id ?? 'mmkv.default',
      directory: options.directory,
      isReadOnly: options.readOnly ?? false,
      isEncrypted: options.encryption !== undefined && options.encryption.cipher !== 'none',
    });
  };

  const openTemporary = (options?: TemporaryOpenOptions): MMKVStore => {
    const config = raw.swiftmmkv_configuration_create_temporary();
    let dir: string;
    try {
      dir = raw.swiftmmkv_configuration_directory(config);
      if (options?.mode !== undefined) {
        raw.swiftmmkv_configuration_set_mode(config, encodeMode(options.mode));
      }
      if (options !== undefined) {
        applyOptionalConfig(raw, config, options);
      }
    } catch (err) {
      raw.swiftmmkv_configuration_destroy(config);
      throw err;
    }
    return openFromConfig(config, {
      id: options?.id ?? 'mmkv.default',
      directory: dir,
      isReadOnly: options?.readOnly ?? false,
      isEncrypted: options?.encryption !== undefined && options.encryption.cipher !== 'none',
    });
  };

  const createMMKV = (configuration?: MMKVConfiguration): MMKVStore => {
    const dir = resolveDefaultDir(configuration?.path);
    const encryption: Encryption | undefined =
      configuration?.encryption ??
      (configuration?.encryptionKey !== undefined
        ? { cipher: 'aes128', key: configuration.encryptionKey }
        : undefined);

    return open({
      directory: dir,
      mode: configuration?.mode ?? Mode.SINGLE_PROCESS,
      id: configuration?.id,
      readOnly: configuration?.readOnly,
      encryption,
      expectedCapacity: configuration?.expectedCapacity,
      recovery: configuration?.recovery,
      fileProtection: configuration?.fileProtection,
      compareBeforeSet: configuration?.compareBeforeSet,
      itemSizeLimit: configuration?.itemSizeLimit,
      defaultExpiry: configuration?.defaultExpiry,
    });
  };

  const directory = (path: string): MMKVDirectory => new MMKVDirectory(raw, path);

  const existsMMKV = (id: string, path?: string): boolean => {
    return directory(resolveDefaultDir(path)).containsStore(id);
  };

  const deleteMMKV = (id: string, path?: string): boolean => {
    return directory(resolveDefaultDir(path)).removeStore(id);
  };

  return {
    raw,
    open,
    openTemporary,
    createMMKV,
    existsMMKV,
    deleteMMKV,
    directory,
    log,
    subscribeToIntegrityFailures,
  };
}
