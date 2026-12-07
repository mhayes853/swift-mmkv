// Raw backend contract mirroring Sources/CSwiftMMKV/include/swiftmmkv.h one-to-one.

export const SWIFTMMKV_ABI_VERSION = 1 as const;

// Status codes
export const SWIFTMMKV_OK = 0 as const;
export const SWIFTMMKV_OPEN_FAILED = 1 as const;
export const SWIFTMMKV_INVALID_ENCRYPTION_KEY = 2 as const;
export const SWIFTMMKV_REKEY_FAILED = 3 as const;
export const SWIFTMMKV_STORE_IS_OPEN = 4 as const;
export const SWIFTMMKV_STORES_ARE_OPEN = 5 as const;
export const SWIFTMMKV_DIRECTORY_UNREADABLE = 6 as const;
export const SWIFTMMKV_STORE_IS_SUSPENDED = 7 as const;
export const SWIFTMMKV_INVALID_ARGUMENT = 8 as const;
export const SWIFTMMKV_BACKUP_FAILED = 9 as const;
export const SWIFTMMKV_RESTORE_FAILED = 10 as const;
export const SWIFTMMKV_STORES_NOT_BACKED_UP = 11 as const;
export const SWIFTMMKV_STORES_NOT_RESTORED = 12 as const;
export const SWIFTMMKV_BACKUP_INVALID = 13 as const;
export const SWIFTMMKV_BACKUP_IS_STORE_DIRECTORY = 14 as const;
export const SWIFTMMKV_WRITE_FAILED = 15 as const;
export const SWIFTMMKV_APP_GROUP_CONTAINER_UNAVAILABLE = 16 as const;
export const SWIFTMMKV_DISABLE_EXPIRY_FAILED = 17 as const;
export const SWIFTMMKV_UNKNOWN_ERROR = 18 as const;
export const SWIFTMMKV_STORE_IS_CLOSED = 19 as const;

// Expiry
export const SWIFTMMKV_EXPIRY_DEFAULT = 0n;

// Mode
export const SWIFTMMKV_MODE_SINGLE_PROCESS = 0 as const;
export const SWIFTMMKV_MODE_MULTI_PROCESS = 1 as const;

// Encryption
export const SWIFTMMKV_ENCRYPTION_NONE = 0 as const;
export const SWIFTMMKV_ENCRYPTION_AES128 = 1 as const;
export const SWIFTMMKV_ENCRYPTION_AES256 = 2 as const;

// Recovery
export const SWIFTMMKV_RECOVERY_DISCARD = 0 as const;
export const SWIFTMMKV_RECOVERY_RECOVER = 1 as const;

// File protection
export const SWIFTMMKV_FILE_PROTECTION_COMPLETE_UNTIL_FIRST_USER_AUTHENTICATION = 0 as const;
export const SWIFTMMKV_FILE_PROTECTION_NONE = 1 as const;
export const SWIFTMMKV_FILE_PROTECTION_UNCHANGED = 2 as const;

// Logging
export const SWIFTMMKV_LOG_INFO = 1 as const;
export const SWIFTMMKV_LOG_WARNING = 2 as const;
export const SWIFTMMKV_LOG_ERROR = 3 as const;
export const SWIFTMMKV_LOG_NONE = 4 as const;

// Integrity failures
export const SWIFTMMKV_INTEGRITY_FAILURE_CHECKSUM = 0 as const;
export const SWIFTMMKV_INTEGRITY_FAILURE_FILE_LENGTH = 1 as const;

/** Opaque handle wrapping a `swiftmmkv_configuration *`. */
export type ConfigurationHandle = { readonly __swiftmmkv_brand: 'configuration' };

/** Opaque handle wrapping a `swiftmmkv_store *`. */
export type StoreHandle = { readonly __swiftmmkv_brand: 'store' };

/** Opaque handle wrapping a `swiftmmkv_subscription *`. */
export type SubscriptionHandle = { readonly __swiftmmkv_brand: 'subscription' };

/** Opaque `swiftmmkv_expiry` (`uint64_t`) returned by the C expiry constructors. */
export type RawExpiry = bigint;

export interface RawChangeBatch {
  readonly keys: readonly string[];
  readonly isExternal: boolean;
}

export interface RawLogMessage {
  readonly level: number;
  readonly text: string;
  readonly file: string;
  readonly functionName: string;
  readonly line: number;
}

export interface SwiftMMKVRaw {
  // Version & status
  swiftmmkv_abi_version(): number;
  swiftmmkv_status_message(status: number): string;

  // Expiry
  swiftmmkv_expiry_never(): RawExpiry;
  swiftmmkv_expiry_after(seconds: number): RawExpiry;
  swiftmmkv_expiry_at(secondsSince1970: number): RawExpiry;

  // Configuration
  swiftmmkv_configuration_create(directory: string, mode: number): ConfigurationHandle;
  swiftmmkv_configuration_create_temporary(): ConfigurationHandle;
  swiftmmkv_configuration_destroy(configuration: ConfigurationHandle | null): void;
  swiftmmkv_configuration_set_id(configuration: ConfigurationHandle, id: string): void;
  swiftmmkv_configuration_set_directory(
    configuration: ConfigurationHandle,
    directory: string,
  ): void;
  swiftmmkv_configuration_directory(configuration: ConfigurationHandle): string;
  swiftmmkv_configuration_set_mode(configuration: ConfigurationHandle, mode: number): void;
  swiftmmkv_configuration_set_read_only(
    configuration: ConfigurationHandle,
    readOnly: boolean,
  ): void;
  swiftmmkv_configuration_set_encryption(
    configuration: ConfigurationHandle,
    encryption: number,
    key: Uint8Array | null,
  ): void;
  swiftmmkv_configuration_set_expected_capacity(
    configuration: ConfigurationHandle,
    bytes: number,
  ): void;
  swiftmmkv_configuration_set_recovery(configuration: ConfigurationHandle, recovery: number): void;
  swiftmmkv_configuration_set_file_protection(
    configuration: ConfigurationHandle,
    protection: number,
  ): void;
  swiftmmkv_configuration_set_compare_before_set(
    configuration: ConfigurationHandle,
    enabled: boolean,
  ): void;
  swiftmmkv_configuration_set_item_size_limit(
    configuration: ConfigurationHandle,
    bytes: number,
  ): void;
  swiftmmkv_configuration_set_default_expiry(
    configuration: ConfigurationHandle,
    expiry: RawExpiry,
  ): void;

  // Stores
  swiftmmkv_store_open(
    configuration: ConfigurationHandle,
  ): { readonly status: number; readonly store: StoreHandle | null };
  swiftmmkv_store_destroy(store: StoreHandle | null): void;

  // Writes
  swiftmmkv_store_set_bool(
    store: StoreHandle,
    key: string,
    value: boolean,
    expiry: RawExpiry,
  ): boolean;
  swiftmmkv_store_set_int32(
    store: StoreHandle,
    key: string,
    value: number,
    expiry: RawExpiry,
  ): boolean;
  swiftmmkv_store_set_uint32(
    store: StoreHandle,
    key: string,
    value: number,
    expiry: RawExpiry,
  ): boolean;
  swiftmmkv_store_set_int64(
    store: StoreHandle,
    key: string,
    value: bigint,
    expiry: RawExpiry,
  ): boolean;
  swiftmmkv_store_set_uint64(
    store: StoreHandle,
    key: string,
    value: bigint,
    expiry: RawExpiry,
  ): boolean;
  swiftmmkv_store_set_float(
    store: StoreHandle,
    key: string,
    value: number,
    expiry: RawExpiry,
  ): boolean;
  swiftmmkv_store_set_double(
    store: StoreHandle,
    key: string,
    value: number,
    expiry: RawExpiry,
  ): boolean;
  swiftmmkv_store_set_string(
    store: StoreHandle,
    key: string,
    value: string,
    expiry: RawExpiry,
  ): boolean;
  swiftmmkv_store_set_bytes(
    store: StoreHandle,
    key: string,
    value: Uint8Array,
    expiry: RawExpiry,
  ): boolean;
  swiftmmkv_store_set_strings(
    store: StoreHandle,
    key: string,
    values: readonly string[],
    expiry: RawExpiry,
  ): boolean;

  // Reads
  swiftmmkv_store_get_bool(store: StoreHandle, key: string): boolean | undefined;
  swiftmmkv_store_get_int32(store: StoreHandle, key: string): number | undefined;
  swiftmmkv_store_get_uint32(store: StoreHandle, key: string): number | undefined;
  swiftmmkv_store_get_int64(store: StoreHandle, key: string): bigint | undefined;
  swiftmmkv_store_get_uint64(store: StoreHandle, key: string): bigint | undefined;
  swiftmmkv_store_get_float(store: StoreHandle, key: string): number | undefined;
  swiftmmkv_store_get_double(store: StoreHandle, key: string): number | undefined;
  swiftmmkv_store_value_size(store: StoreHandle, key: string): number | undefined;
  swiftmmkv_store_get_string(store: StoreHandle, key: string): string | undefined;
  swiftmmkv_store_get_bytes(store: StoreHandle, key: string): Uint8Array | undefined;
  swiftmmkv_store_get_strings(store: StoreHandle, key: string): string[] | undefined;

  // Keys & removal
  swiftmmkv_store_contains(store: StoreHandle, key: string): boolean;
  swiftmmkv_store_count(store: StoreHandle): number;
  swiftmmkv_store_keys(store: StoreHandle): string[];
  swiftmmkv_store_keys_under(
    store: StoreHandle,
    prefix: string,
    separator: string | null,
  ): string[];
  swiftmmkv_store_remove(store: StoreHandle, key: string): boolean;
  swiftmmkv_store_remove_many(store: StoreHandle, keys: readonly string[]): void;
  swiftmmkv_store_remove_under(
    store: StoreHandle,
    prefix: string,
    separator: string | null,
  ): void;
  swiftmmkv_store_remove_all(store: StoreHandle, keepingCapacity: boolean): void;
  swiftmmkv_store_import_all(store: StoreHandle, source: StoreHandle): number;

  // Exclusive access
  swiftmmkv_store_with_exclusive_lock(
    store: StoreHandle,
    body: (store: StoreHandle) => void,
  ): void;
  swiftmmkv_store_lock_exclusive(store: StoreHandle): boolean;
  swiftmmkv_store_unlock_exclusive(store: StoreHandle): boolean;

  // Changes
  swiftmmkv_subscription_cancel(subscription: SubscriptionHandle | null): void;
  swiftmmkv_store_subscribe(
    store: StoreHandle,
    onChange: (batch: RawChangeBatch) => void,
  ): SubscriptionHandle;
  swiftmmkv_store_subscribe_key(
    store: StoreHandle,
    key: string,
    onChange: (batch: RawChangeBatch) => void,
  ): SubscriptionHandle;
  swiftmmkv_store_subscribe_under(
    store: StoreHandle,
    prefix: string,
    separator: string | null,
    onChange: (batch: RawChangeBatch) => void,
  ): SubscriptionHandle;
  swiftmmkv_store_check_for_external_changes(store: StoreHandle): void;

  // Suspension & closing
  swiftmmkv_store_is_suspended(store: StoreHandle): boolean;
  swiftmmkv_store_suspend(store: StoreHandle): void;
  swiftmmkv_store_resume(store: StoreHandle): void;
  swiftmmkv_store_is_closed(store: StoreHandle): boolean;
  swiftmmkv_store_close(store: StoreHandle): void;

  // Maintenance & backup
  swiftmmkv_store_byte_size(store: StoreHandle): number;
  swiftmmkv_store_used_byte_size(store: StoreHandle): number;
  swiftmmkv_store_trim(store: StoreHandle): void;
  swiftmmkv_store_release_memory(store: StoreHandle): void;
  swiftmmkv_store_sync(store: StoreHandle): void;
  swiftmmkv_store_is_expiry_enabled(store: StoreHandle): boolean;
  swiftmmkv_store_disable_expiry(store: StoreHandle): number;
  swiftmmkv_store_rekey(
    store: StoreHandle,
    encryption: number,
    key: Uint8Array | null,
  ): number;
  swiftmmkv_store_back_up(store: StoreHandle, backup: string): number;
  swiftmmkv_store_restore(
    store: StoreHandle,
    backup: string,
  ): { readonly status: number; readonly restored: boolean };

  // Directories
  swiftmmkv_directory_contains_store(directory: string, id: string): boolean;
  swiftmmkv_directory_is_store_valid(directory: string, id: string): boolean;
  swiftmmkv_directory_remove_store(
    directory: string,
    id: string,
  ): { readonly status: number; readonly removed: boolean };
  swiftmmkv_directory_remove_all_stores(
    directory: string,
  ): { readonly status: number; readonly count: number };
  swiftmmkv_directory_back_up_store(
    directory: string,
    id: string,
    backup: string,
  ): { readonly status: number; readonly backedUp: boolean };
  swiftmmkv_directory_back_up_all_stores(
    directory: string,
    backup: string,
  ): { readonly status: number; readonly count: number };
  swiftmmkv_directory_restore_store(
    directory: string,
    id: string,
    backup: string,
  ): { readonly status: number; readonly restored: boolean };
  swiftmmkv_directory_restore_all_stores(
    directory: string,
    backup: string,
  ): { readonly status: number; readonly count: number };

  // Logging & integrity failures
  swiftmmkv_log_minimum_level(): number;
  swiftmmkv_log_set_minimum_level(level: number): void;
  swiftmmkv_log_set_handler(handler: ((message: RawLogMessage) => void) | null): void;
  swiftmmkv_subscribe_to_integrity_failures(
    onFailure: (id: string, kind: number) => void,
  ): SubscriptionHandle;
}

/** Exhaustive list of every `swiftmmkv_*` C function that a backend must expose. */
export const SWIFTMMKV_RAW_FUNCTIONS: readonly (keyof SwiftMMKVRaw)[] = [
  'swiftmmkv_abi_version',
  'swiftmmkv_status_message',
  'swiftmmkv_expiry_never',
  'swiftmmkv_expiry_after',
  'swiftmmkv_expiry_at',
  'swiftmmkv_configuration_create',
  'swiftmmkv_configuration_create_temporary',
  'swiftmmkv_configuration_destroy',
  'swiftmmkv_configuration_set_id',
  'swiftmmkv_configuration_set_directory',
  'swiftmmkv_configuration_directory',
  'swiftmmkv_configuration_set_mode',
  'swiftmmkv_configuration_set_read_only',
  'swiftmmkv_configuration_set_encryption',
  'swiftmmkv_configuration_set_expected_capacity',
  'swiftmmkv_configuration_set_recovery',
  'swiftmmkv_configuration_set_file_protection',
  'swiftmmkv_configuration_set_compare_before_set',
  'swiftmmkv_configuration_set_item_size_limit',
  'swiftmmkv_configuration_set_default_expiry',
  'swiftmmkv_store_open',
  'swiftmmkv_store_destroy',
  'swiftmmkv_store_set_bool',
  'swiftmmkv_store_set_int32',
  'swiftmmkv_store_set_uint32',
  'swiftmmkv_store_set_int64',
  'swiftmmkv_store_set_uint64',
  'swiftmmkv_store_set_float',
  'swiftmmkv_store_set_double',
  'swiftmmkv_store_set_string',
  'swiftmmkv_store_set_bytes',
  'swiftmmkv_store_set_strings',
  'swiftmmkv_store_get_bool',
  'swiftmmkv_store_get_int32',
  'swiftmmkv_store_get_uint32',
  'swiftmmkv_store_get_int64',
  'swiftmmkv_store_get_uint64',
  'swiftmmkv_store_get_float',
  'swiftmmkv_store_get_double',
  'swiftmmkv_store_value_size',
  'swiftmmkv_store_get_string',
  'swiftmmkv_store_get_bytes',
  'swiftmmkv_store_get_strings',
  'swiftmmkv_store_contains',
  'swiftmmkv_store_count',
  'swiftmmkv_store_keys',
  'swiftmmkv_store_keys_under',
  'swiftmmkv_store_remove',
  'swiftmmkv_store_remove_many',
  'swiftmmkv_store_remove_under',
  'swiftmmkv_store_remove_all',
  'swiftmmkv_store_import_all',
  'swiftmmkv_store_with_exclusive_lock',
  'swiftmmkv_store_lock_exclusive',
  'swiftmmkv_store_unlock_exclusive',
  'swiftmmkv_subscription_cancel',
  'swiftmmkv_store_subscribe',
  'swiftmmkv_store_subscribe_key',
  'swiftmmkv_store_subscribe_under',
  'swiftmmkv_store_check_for_external_changes',
  'swiftmmkv_store_is_suspended',
  'swiftmmkv_store_suspend',
  'swiftmmkv_store_resume',
  'swiftmmkv_store_is_closed',
  'swiftmmkv_store_close',
  'swiftmmkv_store_byte_size',
  'swiftmmkv_store_used_byte_size',
  'swiftmmkv_store_trim',
  'swiftmmkv_store_release_memory',
  'swiftmmkv_store_sync',
  'swiftmmkv_store_is_expiry_enabled',
  'swiftmmkv_store_disable_expiry',
  'swiftmmkv_store_rekey',
  'swiftmmkv_store_back_up',
  'swiftmmkv_store_restore',
  'swiftmmkv_directory_contains_store',
  'swiftmmkv_directory_is_store_valid',
  'swiftmmkv_directory_remove_store',
  'swiftmmkv_directory_remove_all_stores',
  'swiftmmkv_directory_back_up_store',
  'swiftmmkv_directory_back_up_all_stores',
  'swiftmmkv_directory_restore_store',
  'swiftmmkv_directory_restore_all_stores',
  'swiftmmkv_log_minimum_level',
  'swiftmmkv_log_set_minimum_level',
  'swiftmmkv_log_set_handler',
  'swiftmmkv_subscribe_to_integrity_failures',
];

/**
 * Verifies that `raw` implements the exact ABI version this package was built against.
 * Throws an `Error` on mismatch or missing functions.
 */
export function assertBackendCompatible(raw: SwiftMMKVRaw): void {
  if (typeof raw.swiftmmkv_abi_version !== 'function') {
    throw new Error('SwiftMMKV backend does not expose swiftmmkv_abi_version()');
  }
  const actual = raw.swiftmmkv_abi_version();
  if (actual !== SWIFTMMKV_ABI_VERSION) {
    throw new Error(
      `SwiftMMKV ABI version mismatch: expected ${SWIFTMMKV_ABI_VERSION}, got ${actual}`,
    );
  }
  for (const name of SWIFTMMKV_RAW_FUNCTIONS) {
    if (typeof raw[name] !== 'function') {
      throw new Error(`SwiftMMKV backend is missing required raw function "${name}"`);
    }
  }
}
