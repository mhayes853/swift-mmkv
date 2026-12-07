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

const STATUS_TO_RAW = {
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
} as const;

export type MMKVStatus = keyof typeof STATUS_TO_RAW;

const RAW_TO_STATUS = new Map<number, MMKVStatus>(
  (Object.entries(STATUS_TO_RAW) as [MMKVStatus, number][]).map(([status, code]) => [code, status]),
);

export function statusFromRaw(rawStatus: number): MMKVStatus {
  return RAW_TO_STATUS.get(rawStatus) ?? 'unknown-error';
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
  if (status === SWIFTMMKV_OK) return;
  const code = statusFromRaw(status);
  throw new MMKVError(code, raw.swiftmmkv_status_message(status) || `SwiftMMKV error (${status})`, status);
}
