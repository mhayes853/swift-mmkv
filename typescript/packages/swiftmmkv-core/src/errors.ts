import {
  SWIFTMMKV_APP_GROUP_CONTAINER_UNAVAILABLE,
  SWIFTMMKV_BACKUP_FAILED,
  SWIFTMMKV_BACKUP_INVALID,
  SWIFTMMKV_BACKUP_IS_STORE_DIRECTORY,
  SWIFTMMKV_DIRECTORY_UNREADABLE,
  SWIFTMMKV_DISABLE_EXPIRY_FAILED,
  SWIFTMMKV_INVALID_ARGUMENT,
  SWIFTMMKV_INVALID_ENCRYPTION_KEY,
  SWIFTMMKV_OK,
  SWIFTMMKV_OPEN_FAILED,
  SWIFTMMKV_REKEY_FAILED,
  SWIFTMMKV_RESTORE_FAILED,
  SWIFTMMKV_STORES_ARE_OPEN,
  SWIFTMMKV_STORES_NOT_BACKED_UP,
  SWIFTMMKV_STORES_NOT_RESTORED,
  SWIFTMMKV_STORE_IS_CLOSED,
  SWIFTMMKV_STORE_IS_OPEN,
  SWIFTMMKV_STORE_IS_SUSPENDED,
  SWIFTMMKV_UNKNOWN_ERROR,
  SWIFTMMKV_WRITE_FAILED,
  type SwiftMMKVRaw,
} from './raw.js';

export type MMKVStatus =
  | 'open-failed'
  | 'invalid-encryption-key'
  | 'rekey-failed'
  | 'store-is-open'
  | 'stores-are-open'
  | 'directory-unreadable'
  | 'store-is-suspended'
  | 'invalid-argument'
  | 'backup-failed'
  | 'restore-failed'
  | 'stores-not-backed-up'
  | 'stores-not-restored'
  | 'backup-invalid'
  | 'backup-is-store-directory'
  | 'write-failed'
  | 'app-group-container-unavailable'
  | 'disable-expiry-failed'
  | 'unknown-error'
  | 'store-is-closed';

const RAW_TO_STATUS: Readonly<Record<number, MMKVStatus>> = {
  [SWIFTMMKV_OPEN_FAILED]: 'open-failed',
  [SWIFTMMKV_INVALID_ENCRYPTION_KEY]: 'invalid-encryption-key',
  [SWIFTMMKV_REKEY_FAILED]: 'rekey-failed',
  [SWIFTMMKV_STORE_IS_OPEN]: 'store-is-open',
  [SWIFTMMKV_STORES_ARE_OPEN]: 'stores-are-open',
  [SWIFTMMKV_DIRECTORY_UNREADABLE]: 'directory-unreadable',
  [SWIFTMMKV_STORE_IS_SUSPENDED]: 'store-is-suspended',
  [SWIFTMMKV_INVALID_ARGUMENT]: 'invalid-argument',
  [SWIFTMMKV_BACKUP_FAILED]: 'backup-failed',
  [SWIFTMMKV_RESTORE_FAILED]: 'restore-failed',
  [SWIFTMMKV_STORES_NOT_BACKED_UP]: 'stores-not-backed-up',
  [SWIFTMMKV_STORES_NOT_RESTORED]: 'stores-not-restored',
  [SWIFTMMKV_BACKUP_INVALID]: 'backup-invalid',
  [SWIFTMMKV_BACKUP_IS_STORE_DIRECTORY]: 'backup-is-store-directory',
  [SWIFTMMKV_WRITE_FAILED]: 'write-failed',
  [SWIFTMMKV_APP_GROUP_CONTAINER_UNAVAILABLE]: 'app-group-container-unavailable',
  [SWIFTMMKV_DISABLE_EXPIRY_FAILED]: 'disable-expiry-failed',
  [SWIFTMMKV_UNKNOWN_ERROR]: 'unknown-error',
  [SWIFTMMKV_STORE_IS_CLOSED]: 'store-is-closed',
};

const STATUS_TO_RAW: Readonly<Record<MMKVStatus, number>> = {
  'open-failed': SWIFTMMKV_OPEN_FAILED,
  'invalid-encryption-key': SWIFTMMKV_INVALID_ENCRYPTION_KEY,
  'rekey-failed': SWIFTMMKV_REKEY_FAILED,
  'store-is-open': SWIFTMMKV_STORE_IS_OPEN,
  'stores-are-open': SWIFTMMKV_STORES_ARE_OPEN,
  'directory-unreadable': SWIFTMMKV_DIRECTORY_UNREADABLE,
  'store-is-suspended': SWIFTMMKV_STORE_IS_SUSPENDED,
  'invalid-argument': SWIFTMMKV_INVALID_ARGUMENT,
  'backup-failed': SWIFTMMKV_BACKUP_FAILED,
  'restore-failed': SWIFTMMKV_RESTORE_FAILED,
  'stores-not-backed-up': SWIFTMMKV_STORES_NOT_BACKED_UP,
  'stores-not-restored': SWIFTMMKV_STORES_NOT_RESTORED,
  'backup-invalid': SWIFTMMKV_BACKUP_INVALID,
  'backup-is-store-directory': SWIFTMMKV_BACKUP_IS_STORE_DIRECTORY,
  'write-failed': SWIFTMMKV_WRITE_FAILED,
  'app-group-container-unavailable': SWIFTMMKV_APP_GROUP_CONTAINER_UNAVAILABLE,
  'disable-expiry-failed': SWIFTMMKV_DISABLE_EXPIRY_FAILED,
  'unknown-error': SWIFTMMKV_UNKNOWN_ERROR,
  'store-is-closed': SWIFTMMKV_STORE_IS_CLOSED,
};

export function statusFromRaw(rawStatus: number): MMKVStatus {
  return RAW_TO_STATUS[rawStatus] ?? 'unknown-error';
}

export function rawFromStatus(status: MMKVStatus): number {
  return STATUS_TO_RAW[status];
}

/** Error thrown for any non-`SWIFTMMKV_OK` status returned by the native library. */
export class MMKVError extends Error {
  readonly code: MMKVStatus;
  readonly rawStatus: number;

  constructor(code: MMKVStatus, message: string, rawStatus = rawFromStatus(code)) {
    super(message);
    this.name = 'MMKVError';
    this.code = code;
    this.rawStatus = rawStatus;
    Object.setPrototypeOf(this, new.target.prototype);
  }
}

export function throwIfNotOk(raw: SwiftMMKVRaw, status: number): void {
  if (status === SWIFTMMKV_OK) {
    return;
  }
  const code = statusFromRaw(status);
  const message = raw.swiftmmkv_status_message(status) || `SwiftMMKV error (${status})`;
  throw new MMKVError(code, message, status);
}
