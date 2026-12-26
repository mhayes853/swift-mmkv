import { createChangeBatch, narrowChangeBatch, type ChangeBatch } from './changes/batch.js';
import { createChangesAsyncIterable } from './changes/queue.js';
import { createSubscription, DISPOSE, type ChangesOptions, type Subscription } from './changes/subscription.js';
import { latestValues, readResult } from './changes/values.js';
import {
  readSnapshot,
  subscribeSnapshot,
  type CoreSnapshot,
  type KeyValue,
  type SnapshotKeys,
} from './snapshot.js';
import { resolveDirectoryPath, type MMKVDirectory } from './directory.js';
import { MMKVError, throwIfNotOk } from './errors.js';
import { encodeExpiry } from './expiry.js';
import { logControllerFor, type MMKVLogController } from './logging.js';
import {
  decodeJson,
  encodeJson,
  type AnyJsonOptions,
  type JsonKeyOptions,
  type SchemaJsonReadOptions,
} from './json.js';
import {
  isMMKVKey,
  KEY_FIELDS,
  KEY_READ,
  KEY_WRITE,
  keyNamesOf,
  type KeyResult,
  type MMKVKey,
  type NamedKey,
  type StorableValue,
  type WriteOptions,
} from './keys.js';
import {
  MHKV_ENCRYPTION_AES128,
  MHKV_ENCRYPTION_AES256,
  MHKV_ENCRYPTION_NONE,
  type RawChangeBatch,
  type StoreHandle,
  type SubscriptionHandle,
  type MHKVRaw,
} from './raw.js';
import type { SchemaOutput, StandardSchemaV1 } from './standard-schema.js';
import { encodeUtf8 } from './utf8.js';

export type Encryption =
  | { readonly cipher: 'none' }
  | { readonly cipher: 'aes128'; readonly key: string | Uint8Array }
  | { readonly cipher: 'aes256'; readonly key: string | Uint8Array };

export type PlainWritableValue = boolean | number | string | Uint8Array | ArrayBuffer;

export type LockResult<T> =
  | { readonly locked: true; readonly value: T }
  | { readonly locked: false };

export interface StoreMetadata {
  readonly id: string;
  readonly directory: string;
  readonly isReadOnly: boolean;
  readonly isEncrypted: boolean;
}

export function encodeEncryption(encryption: Encryption): {
  readonly cipher: number;
  readonly keyBytes: Uint8Array | null;
} {
  if (encryption.cipher === 'none') {
    return { cipher: MHKV_ENCRYPTION_NONE, keyBytes: null };
  }
  const cipher =
    encryption.cipher === 'aes128' ? MHKV_ENCRYPTION_AES128 : MHKV_ENCRYPTION_AES256;
  const keyBytes =
    typeof encryption.key === 'string' ? encodeUtf8(encryption.key) : encryption.key;
  return { cipher, keyBytes };
}

const storeFinalizer =
  typeof FinalizationRegistry === 'function'
    ? new FinalizationRegistry<{ readonly raw: MHKVRaw; readonly handle: StoreHandle }>(
        ({ raw, handle }) => raw.mhkv_store_destroy(handle),
      )
    : null;

/** Per-thread lock depth keyed by store identity (`directory\0id`), preventing close/suspend inside lock. */
const activeLockDepths = new Map<string, number>();

type NamedMMKVKey = NamedKey & { readonly [KEY_READ]: unknown };

const toUint8Array = (value: Uint8Array | ArrayBuffer): Uint8Array =>
  value instanceof Uint8Array ? value : new Uint8Array(value);

function toArrayBuffer(bytes: Uint8Array): ArrayBuffer {
  if (
    bytes.buffer instanceof ArrayBuffer &&
    bytes.byteOffset === 0 &&
    bytes.byteLength === bytes.buffer.byteLength
  ) {
    return bytes.buffer;
  }
  const copy = new Uint8Array(bytes.byteLength);
  copy.set(bytes);
  return copy.buffer;
}

export class MMKVStore implements Iterable<string>, Disposable {
  readonly id: string;
  readonly directory: string;
  readonly isReadOnly: boolean;
  #isEncrypted: boolean;
  readonly #raw: MHKVRaw;
  readonly #handle: StoreHandle;
  readonly #lockKey: string;

  /** @internal */
  constructor(raw: MHKVRaw, handle: StoreHandle, metadata: StoreMetadata) {
    this.#raw = raw;
    this.#handle = handle;
    this.id = metadata.id;
    this.directory = metadata.directory;
    this.isReadOnly = metadata.isReadOnly;
    this.#isEncrypted = metadata.isEncrypted;
    this.#lockKey = `${metadata.directory}\0${metadata.id}`;
    storeFinalizer?.register(this, { raw, handle });
  }

  /** @internal */
  get _rawHandle(): StoreHandle {
    return this.#handle;
  }

  /** The same logging configuration and destination as the backend that opened the store. */
  get log(): MMKVLogController {
    return logControllerFor(this.#raw);
  }

  get isEncrypted(): boolean {
    return this.#isEncrypted;
  }

  #expiry(options?: WriteOptions) {
    return encodeExpiry(this.#raw, options?.expiry);
  }

  #wrapSub(
    register: (onChange: (rawBatch: RawChangeBatch) => void) => SubscriptionHandle,
    listener: (batch: ChangeBatch) => void,
  ): Subscription {
    const handle = register((rawBatch) =>
      listener(createChangeBatch(this.#raw, this, rawBatch)),
    );
    return createSubscription(() => this.#raw.mhkv_subscription_cancel(handle));
  }

  // MARK: - Typed writes

  setBoolean(key: string, value: boolean, options?: WriteOptions): boolean {
    return this.#raw.mhkv_store_set_bool(this.#handle, key, value, this.#expiry(options));
  }
  setInt32(key: string, value: number, options?: WriteOptions): boolean {
    return this.#raw.mhkv_store_set_int32(this.#handle, key, value, this.#expiry(options));
  }
  setUint32(key: string, value: number, options?: WriteOptions): boolean {
    return this.#raw.mhkv_store_set_uint32(this.#handle, key, value, this.#expiry(options));
  }
  setInt64(key: string, value: bigint, options?: WriteOptions): boolean {
    return this.#raw.mhkv_store_set_int64(this.#handle, key, value, this.#expiry(options));
  }
  setUint64(key: string, value: bigint, options?: WriteOptions): boolean {
    return this.#raw.mhkv_store_set_uint64(this.#handle, key, value, this.#expiry(options));
  }
  setFloat(key: string, value: number, options?: WriteOptions): boolean {
    return this.#raw.mhkv_store_set_float(this.#handle, key, value, this.#expiry(options));
  }
  setDouble(key: string, value: number, options?: WriteOptions): boolean {
    return this.#raw.mhkv_store_set_double(this.#handle, key, value, this.#expiry(options));
  }
  setString(key: string, value: string, options?: WriteOptions): boolean {
    return this.#raw.mhkv_store_set_string(this.#handle, key, value, this.#expiry(options));
  }
  setBytes(key: string, value: Uint8Array | ArrayBuffer, options?: WriteOptions): boolean {
    return this.#raw.mhkv_store_set_bytes(
      this.#handle,
      key,
      toUint8Array(value),
      this.#expiry(options),
    );
  }
  setStrings(key: string, values: readonly string[], options?: WriteOptions): boolean {
    return this.#raw.mhkv_store_set_strings(this.#handle, key, values, this.#expiry(options));
  }
  setJSON<T>(
    key: string,
    value: T,
    options?: WriteOptions & { readonly replacer?: (key: string, value: unknown) => unknown },
  ): boolean {
    return this.setString(key, encodeJson(key, value, { replacer: options?.replacer }), options);
  }

  // Unified set: accepts typed Key<T> OR react-native-mmkv plain primitives.
  set<T>(key: MMKVKey<T, boolean, boolean>, value: NoInfer<T>, options?: WriteOptions): boolean;
  set(key: string, value: PlainWritableValue, options?: WriteOptions): boolean;
  set(
    key: string | MMKVKey<unknown, boolean, boolean>,
    value: unknown,
    options?: WriteOptions,
  ): boolean {
    if (isMMKVKey(key)) return key[KEY_WRITE](this, value, options);
    if (typeof value === 'boolean') return this.setBoolean(key, value, options);
    if (typeof value === 'number') return this.setDouble(key, value, options);
    if (typeof value === 'string') return this.setString(key, value, options);
    if (value instanceof Uint8Array || value instanceof ArrayBuffer) {
      return this.setBytes(key, value, options);
    }
    if (typeof value === 'bigint') {
      throw new TypeError(
        'Cannot write bigint via untyped set(); use setInt64(), setUint64(), or a typed Key.int64()/Key.uint64()',
      );
    }
    throw new TypeError(`Unsupported value type for set("${key}"): ${typeof value}`);
  }

  // MARK: - Typed reads

  getBoolean(key: string): boolean | undefined {
    return this.#raw.mhkv_store_get_bool(this.#handle, key);
  }
  getInt32(key: string): number | undefined {
    return this.#raw.mhkv_store_get_int32(this.#handle, key);
  }
  getUint32(key: string): number | undefined {
    return this.#raw.mhkv_store_get_uint32(this.#handle, key);
  }
  getInt64(key: string): bigint | undefined {
    return this.#raw.mhkv_store_get_int64(this.#handle, key);
  }
  getUint64(key: string): bigint | undefined {
    return this.#raw.mhkv_store_get_uint64(this.#handle, key);
  }
  getFloat(key: string): number | undefined {
    return this.#raw.mhkv_store_get_float(this.#handle, key);
  }
  getDouble(key: string): number | undefined {
    return this.#raw.mhkv_store_get_double(this.#handle, key);
  }
  /** Alias for `getDouble` (react-native-mmkv compatibility). */
  getNumber(key: string): number | undefined {
    return this.getDouble(key);
  }
  getString(key: string): string | undefined {
    return this.#raw.mhkv_store_get_string(this.#handle, key);
  }
  getBytes(key: string): Uint8Array | undefined {
    return this.#raw.mhkv_store_get_bytes(this.#handle, key);
  }
  /** Returns stored bytes as an `ArrayBuffer` (react-native-mmkv compatibility). */
  getBuffer(key: string): ArrayBuffer | undefined {
    const bytes = this.getBytes(key);
    return bytes === undefined ? undefined : toArrayBuffer(bytes);
  }
  getStrings(key: string): string[] | undefined {
    return this.#raw.mhkv_store_get_strings(this.#handle, key);
  }
  valueSize(key: string): number | undefined {
    return this.#raw.mhkv_store_value_size(this.#handle, key);
  }
  getJSON<S extends StandardSchemaV1<any, any>>(
    key: string,
    options: SchemaJsonReadOptions<S>,
  ): SchemaOutput<S> | undefined;
  getJSON<T = unknown>(key: string, options?: JsonKeyOptions<T>): T | undefined;
  getJSON<T>(key: string, options?: AnyJsonOptions<T>): T | undefined {
    const raw = this.getString(key);
    return raw === undefined ? undefined : decodeJson<T>(key, raw, options);
  }

  get<T>(key: MMKVKey<T, true, boolean>): T;
  get<T>(key: MMKVKey<T, false, boolean>): T | undefined;
  get<T>(key: MMKVKey<T, boolean, boolean>): T | undefined {
    return key[KEY_READ](this);
  }

  // MARK: - Keys, iteration & removal

  /** Whether `key` has a value, or any of its keys does for an object stored under several. */
  contains(key: string | NamedMMKVKey): boolean {
    return keyNamesOf(key).some((name) => this.#raw.mhkv_store_contains(this.#handle, name));
  }
  get count(): number {
    return this.#raw.mhkv_store_count(this.#handle);
  }
  get keys(): Set<string> {
    return new Set(this.getAllKeys());
  }
  /** Returns all keys as an array (react-native-mmkv compatibility). */
  getAllKeys(): string[] {
    return this.#raw.mhkv_store_keys(this.#handle);
  }
  keysUnder(prefix: string, separator?: string): string[] {
    return this.#raw.mhkv_store_keys_under(this.#handle, prefix, separator ?? null);
  }
  [Symbol.iterator](): IterableIterator<string> {
    return this.getAllKeys()[Symbol.iterator]();
  }

  remove(key: string | NamedMMKVKey): boolean {
    const names = keyNamesOf(key);
    const removeAll = (): boolean => {
      let isRemoved = false;
      for (const name of names) {
        isRemoved = this.#raw.mhkv_store_remove(this.#handle, name) || isRemoved;
      }
      return isRemoved;
    };
    if (names.length === 1) return removeAll();
    const result = this.withExclusiveLock(removeAll);
    return result.locked && result.value;
  }
  removeMany(keys: Iterable<string>): void {
    this.#raw.mhkv_store_remove_many(this.#handle, Array.isArray(keys) ? keys : [...keys]);
  }
  removeUnder(prefix: string, separator?: string): void {
    this.#raw.mhkv_store_remove_under(this.#handle, prefix, separator ?? null);
  }
  removeAll(options?: { readonly keepingCapacity?: boolean }): void {
    this.#raw.mhkv_store_remove_all(this.#handle, options?.keepingCapacity ?? false);
  }
  /** Alias for `removeAll()` (react-native-mmkv compatibility). */
  clearAll(): void {
    this.removeAll();
  }
  importAll(source: MMKVStore): number {
    return this.#raw.mhkv_store_import_all(this.#handle, source.#handle);
  }
  /** Alias for `importAll()` (react-native-mmkv compatibility). */
  importAllFrom(source: MMKVStore): number {
    return this.importAll(source);
  }

  // MARK: - Exclusive access & atomic update

  withExclusiveLock<T>(
    body: [T] extends [never]
      ? (store: MMKVStore) => T
      : [T] extends [PromiseLike<unknown>]
        ? never
        : (store: MMKVStore) => T,
  ): LockResult<T> {
    if (!this.#raw.mhkv_store_lock_exclusive(this.#handle)) {
      return { locked: false };
    }

    activeLockDepths.set(this.#lockKey, (activeLockDepths.get(this.#lockKey) ?? 0) + 1);
    let bodyError: unknown;
    let hasBodyError = false;
    let value!: T;

    try {
      value = (body as (store: MMKVStore) => T)(this);
      if (
        value !== null &&
        typeof value === 'object' &&
        typeof (value as unknown as PromiseLike<unknown>).then === 'function'
      ) {
        throw new TypeError(
          'withExclusiveLock() callback must be synchronous and cannot return a Promise',
        );
      }
    } catch (err) {
      bodyError = err;
      hasBodyError = true;
    } finally {
      const nextDepth = (activeLockDepths.get(this.#lockKey) ?? 1) - 1;
      if (nextDepth <= 0) activeLockDepths.delete(this.#lockKey);
      else activeLockDepths.set(this.#lockKey, nextDepth);

      if (!this.#raw.mhkv_store_unlock_exclusive(this.#handle) && !hasBodyError) {
        throw new Error(
          'mhkv_store_unlock_exclusive returned false after lock succeeded (thread mismatch)',
        );
      }
    }

    if (hasBodyError) throw bodyError;
    return { locked: true, value };
  }

  update<T extends StorableValue>(
    key: MMKVKey<T, true, boolean>,
    updater: (current: T) => NoInfer<T> | undefined,
    options?: WriteOptions,
  ): boolean;
  update<T extends StorableValue>(
    key: MMKVKey<T, false, boolean>,
    updater: (current: T | undefined) => NoInfer<T> | undefined,
    options?: WriteOptions,
  ): boolean;
  update<T extends StorableValue>(
    key: MMKVKey<T, boolean, boolean>,
    updater: (current: T | undefined) => NoInfer<T> | undefined,
    options?: WriteOptions,
  ): boolean {
    const result = this.withExclusiveLock((s) => {
      const next = updater(key[KEY_READ](s));
      if (next === undefined) {
        s.remove(key);
        return true;
      }
      return key[KEY_WRITE](s, next, options);
    });
    return result.locked ? result.value : false;
  }

  // MARK: - Changes & subscriptions

  subscribe(listener: (batch: ChangeBatch) => void): Subscription {
    return this.#wrapSub((cb) => this.#raw.mhkv_store_subscribe(this.#handle, cb), listener);
  }
  subscribeKey(key: string | NamedMMKVKey, listener: (batch: ChangeBatch) => void): Subscription {
    const name = typeof key === 'string' ? key : key.name;
    const fields = typeof key === 'string' ? undefined : key[KEY_FIELDS];
    if (fields === undefined) {
      return this.#wrapSub(
        (cb) => this.#raw.mhkv_store_subscribe_key(this.#handle, name, cb),
        listener,
      );
    }
    const names = new Set(fields.names);
    return this.subscribeUnder(
      name,
      (batch) => {
        const narrowed = narrowChangeBatch(this.#raw, this, batch, names);
        if (narrowed !== undefined) listener(narrowed);
      },
      { separator: fields.separator },
    );
  }
  subscribeUnder(
    prefix: string,
    listener: (batch: ChangeBatch) => void,
    options?: { readonly separator?: string },
  ): Subscription {
    return this.#wrapSub(
      (cb) =>
        this.#raw.mhkv_store_subscribe_under(
          this.#handle,
          prefix,
          options?.separator ?? null,
          cb,
        ),
      listener,
    );
  }

  subscribeValue<T>(key: MMKVKey<T, true, false>, listener: (value: T) => void): Subscription;
  subscribeValue<T>(
    key: MMKVKey<T, false, false>,
    listener: (value: T | undefined) => void,
  ): Subscription;
  subscribeValue<T>(
    key: MMKVKey<T, true, true>,
    listener: (result: KeyResult<T>) => void,
  ): Subscription;
  subscribeValue<T>(
    key: MMKVKey<T, false, true>,
    listener: (result: KeyResult<T | undefined>) => void,
  ): Subscription;
  subscribeValue<T>(
    key: MMKVKey<T, boolean, boolean>,
    listener:
      | ((value: T) => void)
      | ((value: T | undefined) => void)
      | ((result: KeyResult<T>) => void)
      | ((result: KeyResult<T | undefined>) => void),
  ): Subscription {
    const emit = (): void => {
      if (key.isCoded) {
        try {
          (listener as (r: KeyResult<T | undefined>) => void)({ ok: true, value: key[KEY_READ](this) });
        } catch (error) {
          (listener as (r: KeyResult<T | undefined>) => void)({ ok: false, error });
        }
      } else {
        (listener as (v: T | undefined) => void)(key[KEY_READ](this));
      }
    };
    const sub = this.subscribeKey(key, emit);
    emit();
    return sub;
  }

  /** react-native-mmkv compatibility: fires once per changed key in each batch. */
  addOnValueChangedListener(listener: (key: string) => void): Subscription {
    return this.subscribe((batch) => {
      for (const key of batch.keys) listener(key);
    });
  }

  /**
   * The changes made to the store from when iteration begins, until the store is closed, the
   * `signal` is aborted, or the loop ends.
   *
   * A consumer that falls behind misses no key, but receives the batches that are waiting merged by
   * kind: one `'local-keys'` batch, one `'external-keys'` batch, each with its keys once in the order
   * they first changed, and one `'whole-store'` batch for each reason. A waiting whole-store batch
   * takes the place of waiting external keys. The merged batches arrive in the order the first of
   * each did.
   */
  changes(options?: ChangesOptions): AsyncIterable<ChangeBatch> {
    return createChangesAsyncIterable(
      this.#raw,
      this,
      (listener) => this.subscribe(listener),
      options,
    );
  }
  values<T>(key: MMKVKey<T, true, boolean>, options?: ChangesOptions): AsyncIterable<T>;
  values<T>(
    key: MMKVKey<T, false, boolean>,
    options?: ChangesOptions,
  ): AsyncIterable<T | undefined>;
  values<T>(
    key: MMKVKey<T, boolean, boolean>,
    options?: ChangesOptions,
  ): AsyncIterable<T | undefined> {
    return latestValues(
      this,
      (listener) => this.subscribeKey(key, listener),
      () => ({ locked: true, value: key[KEY_READ](this) }),
      options,
    );
  }

  /** Like `values`, but a failed decode is delivered as a result and observation continues. */
  valueResults<K extends MMKVKey<any>>(
    key: K,
    options?: ChangesOptions,
  ): AsyncIterable<KeyResult<KeyValue<K>>> {
    return latestValues(
      this,
      (listener) => this.subscribeKey(key, listener),
      () => ({ locked: true, value: readResult(this, key) }),
      options,
    );
  }

  /** Read the selected keys together under one lock. A failed decode throws KeyCodingError. */
  snapshot<K extends SnapshotKeys>(keys: K): LockResult<CoreSnapshot<K>> {
    return readSnapshot(this, keys, (key) => key[KEY_READ](this)) as LockResult<CoreSnapshot<K>>;
  }

  /** The current snapshot and the latest after each relevant batch. Waits through suspension. */
  snapshots<K extends SnapshotKeys>(keys: K, options?: ChangesOptions): AsyncIterable<CoreSnapshot<K>> {
    const selection = { ...keys };
    return latestValues(
      this,
      (listener) => subscribeSnapshot(this, selection, listener),
      () => this.snapshot(selection),
      options,
    );
  }

  checkForExternalChanges(): void {
    this.#raw.mhkv_store_check_for_external_changes(this.#handle);
  }

  // MARK: - Suspension & closing

  #assertNotInsideLock(action: string): void {
    if ((activeLockDepths.get(this.#lockKey) ?? 0) > 0) {
      throw new MMKVError(
        'invalid-argument',
        `Cannot ${action} a store from inside its own withExclusiveLock() block`,
      );
    }
  }

  get isSuspended(): boolean {
    return this.#raw.mhkv_store_is_suspended(this.#handle);
  }
  suspend(): void {
    this.#assertNotInsideLock('suspend');
    this.#raw.mhkv_store_suspend(this.#handle);
  }
  resume(): void {
    this.#raw.mhkv_store_resume(this.#handle);
  }
  get isClosed(): boolean {
    return this.#raw.mhkv_store_is_closed(this.#handle);
  }
  close(): void {
    this.#assertNotInsideLock('close');
    this.#raw.mhkv_store_close(this.#handle);
  }
  [DISPOSE](): void {
    this.close();
  }

  // MARK: - Maintenance, rekey & backup

  get byteSize(): number {
    return this.#raw.mhkv_store_byte_size(this.#handle);
  }
  /** Alias for `byteSize` (react-native-mmkv compatibility). */
  get size(): number {
    return this.byteSize;
  }
  get usedByteSize(): number {
    return this.#raw.mhkv_store_used_byte_size(this.#handle);
  }
  trim(): void {
    this.#raw.mhkv_store_trim(this.#handle);
  }
  releaseMemory(): void {
    this.#raw.mhkv_store_release_memory(this.#handle);
  }
  /** Writes the contents to disk before returning; throws an `MMKVError` when that fails. */
  sync(): void {
    throwIfNotOk(this.#raw, this.#raw.mhkv_store_sync(this.#handle));
  }
  get isExpiryEnabled(): boolean {
    return this.#raw.mhkv_store_is_expiry_enabled(this.#handle);
  }
  disableExpiry(): void {
    throwIfNotOk(this.#raw, this.#raw.mhkv_store_disable_expiry(this.#handle));
  }
  rekey(encryption: Encryption): void {
    const { cipher, keyBytes } = encodeEncryption(encryption);
    throwIfNotOk(this.#raw, this.#raw.mhkv_store_rekey(this.#handle, cipher, keyBytes));
    this.#isEncrypted = encryption.cipher !== 'none';
  }
  /** react-native-mmkv compatibility: string re-encrypts with AES-128; undefined decrypts. */
  recrypt(key?: string): void {
    this.rekey(key === undefined ? { cipher: 'none' } : { cipher: 'aes128', key });
  }
  backUp(backupDirectory: string | MMKVDirectory): void {
    throwIfNotOk(
      this.#raw,
      this.#raw.mhkv_store_back_up(this.#handle, resolveDirectoryPath(backupDirectory)),
    );
  }
  restore(backupDirectory: string | MMKVDirectory): boolean {
    const { status, restored } = this.#raw.mhkv_store_restore(
      this.#handle,
      resolveDirectoryPath(backupDirectory),
    );
    throwIfNotOk(this.#raw, status);
    return restored;
  }
}
