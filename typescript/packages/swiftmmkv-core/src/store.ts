import {
  createChangeBatch,
  createChangesAsyncIterable,
  createSubscription,
  createValuesAsyncIterable,
  DISPOSE,
  type ChangeBatch,
  type ChangesOptions,
  type Subscription,
} from './changes.js';
import { resolveDirectoryPath, type MMKVDirectory } from './directory.js';
import { MMKVError, throwIfNotOk } from './errors.js';
import { encodeExpiry } from './expiry.js';
import {
  decodeJsonString,
  encodeJsonValue,
  isMMKVKey,
  KEY_READ,
  KEY_WRITE,
  type JsonKeyOptions,
  type KeyResult,
  type MMKVKey,
  type SchemaJsonKeyOptions,
  type WriteOptions,
} from './keys.js';
import {
  SWIFTMMKV_ENCRYPTION_AES128,
  SWIFTMMKV_ENCRYPTION_AES256,
  SWIFTMMKV_ENCRYPTION_NONE,
  type RawChangeBatch,
  type StoreHandle,
  type SubscriptionHandle,
  type SwiftMMKVRaw,
} from './raw.js';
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
    return { cipher: SWIFTMMKV_ENCRYPTION_NONE, keyBytes: null };
  }
  const cipher =
    encryption.cipher === 'aes128' ? SWIFTMMKV_ENCRYPTION_AES128 : SWIFTMMKV_ENCRYPTION_AES256;
  const keyBytes =
    typeof encryption.key === 'string' ? encodeUtf8(encryption.key) : encryption.key;
  return { cipher, keyBytes };
}

const storeFinalizer =
  typeof FinalizationRegistry === 'function'
    ? new FinalizationRegistry<{ readonly raw: SwiftMMKVRaw; readonly handle: StoreHandle }>(
        ({ raw, handle }) => raw.swiftmmkv_store_destroy(handle),
      )
    : null;

/** Per-thread lock depth keyed by store identity (`directory\0id`), preventing close/suspend inside lock. */
const activeLockDepths = new Map<string, number>();

type NamedMMKVKey = { readonly name: string; readonly [KEY_READ]: unknown };

const keyNameOf = (key: string | NamedMMKVKey): string =>
  typeof key === 'string' ? key : key.name;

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
  readonly #raw: SwiftMMKVRaw;
  readonly #handle: StoreHandle;
  readonly #lockKey: string;

  /** @internal */
  constructor(raw: SwiftMMKVRaw, handle: StoreHandle, metadata: StoreMetadata) {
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
    const handle = register((rawBatch) => listener(createChangeBatch(this, rawBatch)));
    return createSubscription(() => this.#raw.swiftmmkv_subscription_cancel(handle));
  }

  // MARK: - Typed writes

  setBoolean(key: string, value: boolean, options?: WriteOptions): boolean {
    return this.#raw.swiftmmkv_store_set_bool(this.#handle, key, value, this.#expiry(options));
  }
  setInt32(key: string, value: number, options?: WriteOptions): boolean {
    return this.#raw.swiftmmkv_store_set_int32(this.#handle, key, value, this.#expiry(options));
  }
  setUint32(key: string, value: number, options?: WriteOptions): boolean {
    return this.#raw.swiftmmkv_store_set_uint32(this.#handle, key, value, this.#expiry(options));
  }
  setInt64(key: string, value: bigint, options?: WriteOptions): boolean {
    return this.#raw.swiftmmkv_store_set_int64(this.#handle, key, value, this.#expiry(options));
  }
  setUint64(key: string, value: bigint, options?: WriteOptions): boolean {
    return this.#raw.swiftmmkv_store_set_uint64(this.#handle, key, value, this.#expiry(options));
  }
  setFloat(key: string, value: number, options?: WriteOptions): boolean {
    return this.#raw.swiftmmkv_store_set_float(this.#handle, key, value, this.#expiry(options));
  }
  setDouble(key: string, value: number, options?: WriteOptions): boolean {
    return this.#raw.swiftmmkv_store_set_double(this.#handle, key, value, this.#expiry(options));
  }
  setString(key: string, value: string, options?: WriteOptions): boolean {
    return this.#raw.swiftmmkv_store_set_string(this.#handle, key, value, this.#expiry(options));
  }
  setBytes(key: string, value: Uint8Array | ArrayBuffer, options?: WriteOptions): boolean {
    return this.#raw.swiftmmkv_store_set_bytes(
      this.#handle,
      key,
      toUint8Array(value),
      this.#expiry(options),
    );
  }
  setStrings(key: string, values: readonly string[], options?: WriteOptions): boolean {
    return this.#raw.swiftmmkv_store_set_strings(this.#handle, key, values, this.#expiry(options));
  }
  setJSON<T>(
    key: string,
    value: T,
    options?: WriteOptions & { readonly replacer?: (key: string, value: unknown) => unknown },
  ): boolean {
    return this.setString(key, encodeJsonValue(value, options?.replacer), options);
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
    return this.#raw.swiftmmkv_store_get_bool(this.#handle, key);
  }
  getInt32(key: string): number | undefined {
    return this.#raw.swiftmmkv_store_get_int32(this.#handle, key);
  }
  getUint32(key: string): number | undefined {
    return this.#raw.swiftmmkv_store_get_uint32(this.#handle, key);
  }
  getInt64(key: string): bigint | undefined {
    return this.#raw.swiftmmkv_store_get_int64(this.#handle, key);
  }
  getUint64(key: string): bigint | undefined {
    return this.#raw.swiftmmkv_store_get_uint64(this.#handle, key);
  }
  getFloat(key: string): number | undefined {
    return this.#raw.swiftmmkv_store_get_float(this.#handle, key);
  }
  getDouble(key: string): number | undefined {
    return this.#raw.swiftmmkv_store_get_double(this.#handle, key);
  }
  /** Alias for `getDouble` (react-native-mmkv compatibility). */
  getNumber(key: string): number | undefined {
    return this.getDouble(key);
  }
  getString(key: string): string | undefined {
    return this.#raw.swiftmmkv_store_get_string(this.#handle, key);
  }
  getBytes(key: string): Uint8Array | undefined {
    return this.#raw.swiftmmkv_store_get_bytes(this.#handle, key);
  }
  /** Returns stored bytes as an `ArrayBuffer` (react-native-mmkv compatibility). */
  getBuffer(key: string): ArrayBuffer | undefined {
    const bytes = this.getBytes(key);
    return bytes === undefined ? undefined : toArrayBuffer(bytes);
  }
  getStrings(key: string): string[] | undefined {
    return this.#raw.swiftmmkv_store_get_strings(this.#handle, key);
  }
  valueSize(key: string): number | undefined {
    return this.#raw.swiftmmkv_store_value_size(this.#handle, key);
  }
  getJSON<T>(key: string, options: SchemaJsonKeyOptions<T>): T | undefined;
  getJSON<T = unknown>(key: string, options?: JsonKeyOptions<T>): T | undefined;
  getJSON<T>(key: string, options?: SchemaJsonKeyOptions<T> | JsonKeyOptions<T>): T | undefined {
    const raw = this.getString(key);
    return raw === undefined ? undefined : decodeJsonString<T>(raw, options);
  }

  get<T>(key: MMKVKey<T, true, boolean>): T;
  get<T>(key: MMKVKey<T, false, boolean>): T | undefined;
  get<T>(key: MMKVKey<T, boolean, boolean>): T | undefined {
    return key[KEY_READ](this);
  }

  // MARK: - Keys, iteration & removal

  contains(key: string | NamedMMKVKey): boolean {
    return this.#raw.swiftmmkv_store_contains(this.#handle, keyNameOf(key));
  }
  get count(): number {
    return this.#raw.swiftmmkv_store_count(this.#handle);
  }
  get keys(): Set<string> {
    return new Set(this.getAllKeys());
  }
  /** Returns all keys as an array (react-native-mmkv compatibility). */
  getAllKeys(): string[] {
    return this.#raw.swiftmmkv_store_keys(this.#handle);
  }
  keysUnder(prefix: string, separator?: string): string[] {
    return this.#raw.swiftmmkv_store_keys_under(this.#handle, prefix, separator ?? null);
  }
  [Symbol.iterator](): IterableIterator<string> {
    return this.getAllKeys()[Symbol.iterator]();
  }

  remove(key: string | NamedMMKVKey): boolean {
    return this.#raw.swiftmmkv_store_remove(this.#handle, keyNameOf(key));
  }
  removeMany(keys: Iterable<string>): void {
    this.#raw.swiftmmkv_store_remove_many(this.#handle, Array.isArray(keys) ? keys : [...keys]);
  }
  removeUnder(prefix: string, separator?: string): void {
    this.#raw.swiftmmkv_store_remove_under(this.#handle, prefix, separator ?? null);
  }
  removeAll(options?: { readonly keepingCapacity?: boolean }): void {
    this.#raw.swiftmmkv_store_remove_all(this.#handle, options?.keepingCapacity ?? false);
  }
  /** Alias for `removeAll()` (react-native-mmkv compatibility). */
  clearAll(): void {
    this.removeAll();
  }
  importAll(source: MMKVStore): number {
    return this.#raw.swiftmmkv_store_import_all(this.#handle, source.#handle);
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
    if (!this.#raw.swiftmmkv_store_lock_exclusive(this.#handle)) {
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

      if (!this.#raw.swiftmmkv_store_unlock_exclusive(this.#handle) && !hasBodyError) {
        throw new Error(
          'swiftmmkv_store_unlock_exclusive returned false after lock succeeded (thread mismatch)',
        );
      }
    }

    if (hasBodyError) throw bodyError;
    return { locked: true, value };
  }

  update<T>(
    key: MMKVKey<T, true, boolean>,
    updater: (current: T) => T | undefined,
    options?: WriteOptions,
  ): boolean;
  update<T>(
    key: MMKVKey<T, false, boolean>,
    updater: (current: T | undefined) => T | undefined,
    options?: WriteOptions,
  ): boolean;
  update<T>(
    key: MMKVKey<T, boolean, boolean>,
    updater: (current: T | undefined) => T | undefined,
    options?: WriteOptions,
  ): boolean {
    const result = this.withExclusiveLock((s) => {
      const next = updater(key[KEY_READ](s));
      if (next === undefined) {
        s.remove(key.name);
        return true;
      }
      return key[KEY_WRITE](s, next, options);
    });
    return result.locked ? result.value : false;
  }

  // MARK: - Changes & subscriptions

  subscribe(listener: (batch: ChangeBatch) => void): Subscription {
    return this.#wrapSub((cb) => this.#raw.swiftmmkv_store_subscribe(this.#handle, cb), listener);
  }
  subscribeKey(key: string | NamedMMKVKey, listener: (batch: ChangeBatch) => void): Subscription {
    return this.#wrapSub(
      (cb) => this.#raw.swiftmmkv_store_subscribe_key(this.#handle, keyNameOf(key), cb),
      listener,
    );
  }
  subscribeUnder(
    prefix: string,
    listener: (batch: ChangeBatch) => void,
    options?: { readonly separator?: string },
  ): Subscription {
    return this.#wrapSub(
      (cb) =>
        this.#raw.swiftmmkv_store_subscribe_under(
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
    const sub = this.subscribeKey(key.name, emit);
    emit();
    return sub;
  }

  /** react-native-mmkv compatibility: fires once per changed key in each batch. */
  addOnValueChangedListener(listener: (key: string) => void): Subscription {
    return this.subscribe((batch) => {
      for (const key of batch.keys) listener(key);
    });
  }

  changes(options?: ChangesOptions): AsyncIterable<ChangeBatch> {
    return createChangesAsyncIterable(this, (listener) => this.subscribe(listener), options);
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
    return createValuesAsyncIterable(
      this,
      key,
      (name, listener) => this.subscribeKey(name, listener),
      options,
    );
  }
  checkForExternalChanges(): void {
    this.#raw.swiftmmkv_store_check_for_external_changes(this.#handle);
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
    return this.#raw.swiftmmkv_store_is_suspended(this.#handle);
  }
  suspend(): void {
    this.#assertNotInsideLock('suspend');
    this.#raw.swiftmmkv_store_suspend(this.#handle);
  }
  resume(): void {
    this.#raw.swiftmmkv_store_resume(this.#handle);
  }
  get isClosed(): boolean {
    return this.#raw.swiftmmkv_store_is_closed(this.#handle);
  }
  close(): void {
    this.#assertNotInsideLock('close');
    this.#raw.swiftmmkv_store_close(this.#handle);
  }
  [DISPOSE](): void {
    this.close();
  }

  // MARK: - Maintenance, rekey & backup

  get byteSize(): number {
    return this.#raw.swiftmmkv_store_byte_size(this.#handle);
  }
  /** Alias for `byteSize` (react-native-mmkv compatibility). */
  get size(): number {
    return this.byteSize;
  }
  get usedByteSize(): number {
    return this.#raw.swiftmmkv_store_used_byte_size(this.#handle);
  }
  trim(): void {
    this.#raw.swiftmmkv_store_trim(this.#handle);
  }
  releaseMemory(): void {
    this.#raw.swiftmmkv_store_release_memory(this.#handle);
  }
  sync(): void {
    this.#raw.swiftmmkv_store_sync(this.#handle);
  }
  get isExpiryEnabled(): boolean {
    return this.#raw.swiftmmkv_store_is_expiry_enabled(this.#handle);
  }
  disableExpiry(): void {
    throwIfNotOk(this.#raw, this.#raw.swiftmmkv_store_disable_expiry(this.#handle));
  }
  rekey(encryption: Encryption): void {
    const { cipher, keyBytes } = encodeEncryption(encryption);
    throwIfNotOk(this.#raw, this.#raw.swiftmmkv_store_rekey(this.#handle, cipher, keyBytes));
    this.#isEncrypted = encryption.cipher !== 'none';
  }
  /** react-native-mmkv compatibility: string re-encrypts with AES-128; undefined decrypts. */
  recrypt(key?: string): void {
    this.rekey(key === undefined ? { cipher: 'none' } : { cipher: 'aes128', key });
  }
  backUp(backupDirectory: string | MMKVDirectory): void {
    throwIfNotOk(
      this.#raw,
      this.#raw.swiftmmkv_store_back_up(this.#handle, resolveDirectoryPath(backupDirectory)),
    );
  }
  restore(backupDirectory: string | MMKVDirectory): boolean {
    const { status, restored } = this.#raw.swiftmmkv_store_restore(
      this.#handle,
      resolveDirectoryPath(backupDirectory),
    );
    throwIfNotOk(this.#raw, status);
    return restored;
  }
}
