import type { Expiry } from './expiry.js';

/** Zero-dependency structural subset of Standard Schema v1 (Zod, Valibot, ArkType, etc.). */
export interface StandardSchemaV1<Output = unknown> {
  readonly '~standard': {
    readonly version: 1;
    readonly vendor: string;
    readonly validate: (
      value: unknown,
    ) =>
      | { readonly value: Output; readonly issues?: undefined }
      | { readonly issues: readonly { readonly message: string }[] };
  };
}

export type KeyResult<T> =
  | { readonly ok: true; readonly value: T }
  | { readonly ok: false; readonly error: unknown };

export interface WriteOptions {
  readonly expiry?: Expiry;
}

export interface JsonKeyOptions<T> {
  readonly default?: T;
  readonly reviver?: (key: string, value: unknown) => unknown;
  readonly replacer?: (key: string, value: unknown) => unknown;
  readonly parse?: (raw: unknown) => T;
}

export interface SchemaJsonKeyOptions<T> {
  readonly schema: StandardSchemaV1<T>;
  readonly default?: T;
  readonly reviver?: (key: string, value: unknown) => unknown;
  readonly replacer?: (key: string, value: unknown) => unknown;
}

export interface CodedKeyOptions<T, Storage extends 'string' | 'bytes' = 'string'> {
  readonly storage?: Storage;
  readonly encode: (value: T) => Storage extends 'bytes' ? Uint8Array : string;
  readonly decode: (raw: Storage extends 'bytes' ? Uint8Array : string) => T;
  readonly default?: T;
}

/** Minimal store reader used internally by typed keys and change batches. */
export interface KeyValueReader {
  getBoolean(key: string): boolean | undefined;
  getInt32(key: string): number | undefined;
  getUint32(key: string): number | undefined;
  getInt64(key: string): bigint | undefined;
  getUint64(key: string): bigint | undefined;
  getFloat(key: string): number | undefined;
  getDouble(key: string): number | undefined;
  getString(key: string): string | undefined;
  getBytes(key: string): Uint8Array | undefined;
  getStrings(key: string): string[] | undefined;
}

/** Minimal store writer used internally by typed keys. */
export interface KeyValueWriter {
  setBoolean(key: string, value: boolean, options?: WriteOptions): boolean;
  setInt32(key: string, value: number, options?: WriteOptions): boolean;
  setUint32(key: string, value: number, options?: WriteOptions): boolean;
  setInt64(key: string, value: bigint, options?: WriteOptions): boolean;
  setUint64(key: string, value: bigint, options?: WriteOptions): boolean;
  setFloat(key: string, value: number, options?: WriteOptions): boolean;
  setDouble(key: string, value: number, options?: WriteOptions): boolean;
  setString(key: string, value: string, options?: WriteOptions): boolean;
  setBytes(key: string, value: Uint8Array | ArrayBuffer, options?: WriteOptions): boolean;
  setStrings(key: string, values: readonly string[], options?: WriteOptions): boolean;
}

export const KEY_READ = Symbol('swiftmmkv.key.read');
export const KEY_WRITE = Symbol('swiftmmkv.key.write');

export interface MMKVKey<
  T,
  HasDefault extends boolean = boolean,
  Coded extends boolean = boolean,
> {
  readonly name: string;
  readonly hasDefault: HasDefault;
  readonly isCoded: Coded;
  readonly defaultValue: HasDefault extends true ? T : undefined;
  readonly [KEY_READ]: (reader: KeyValueReader) => HasDefault extends true ? T : T | undefined;
  readonly [KEY_WRITE]: (
    writer: KeyValueWriter,
    value: T,
    options?: WriteOptions,
  ) => boolean;
}

export function isMMKVKey(value: unknown): value is MMKVKey<unknown> {
  return (
    typeof value === 'object' &&
    value !== null &&
    KEY_READ in value &&
    KEY_WRITE in value &&
    typeof (value as MMKVKey<unknown>).name === 'string'
  );
}

export function validateStandardSchema<T>(schema: StandardSchemaV1<T>, value: unknown): T {
  const result = schema['~standard'].validate(value);
  if (typeof (result as unknown as PromiseLike<unknown>)?.then === 'function') {
    throw new TypeError(
      'Async Standard Schema validators are not supported in synchronous MMKV reads',
    );
  }
  if ('issues' in result && result.issues) {
    const messages = result.issues.map((issue) => issue.message).join('; ');
    throw new Error(`Schema validation failed: ${messages || 'invalid value'}`);
  }
  return (result as { readonly value: T }).value;
}

export function decodeJsonString<T>(
  raw: string,
  options?: SchemaJsonKeyOptions<T> | JsonKeyOptions<T>,
): T {
  const parsed: unknown = JSON.parse(raw, options?.reviver);
  if (options && 'schema' in options && options.schema) {
    return validateStandardSchema(options.schema, parsed);
  }
  if (options && 'parse' in options && options.parse) {
    return options.parse(parsed);
  }
  return parsed as T;
}

export function encodeJsonValue<T>(
  value: T,
  replacer?: (key: string, value: unknown) => unknown,
): string {
  const encoded = JSON.stringify(value, replacer);
  if (encoded === undefined) {
    throw new TypeError('Value cannot be serialized as JSON (JSON.stringify returned undefined)');
  }
  return encoded;
}

interface PrimitiveKeyFactory<T, DefaultInput = T> {
  (name: string): MMKVKey<T, false, false>;
  (name: string, options: { readonly default: DefaultInput }): MMKVKey<T, true, false>;
}

function makeKey<T, HasDefault extends boolean, Coded extends boolean>(
  name: string,
  hasDefault: HasDefault,
  isCoded: Coded,
  defaultValue: HasDefault extends true ? T : undefined,
  read: (reader: KeyValueReader) => T | undefined,
  write: (writer: KeyValueWriter, value: T, options?: WriteOptions) => boolean,
): MMKVKey<T, HasDefault, Coded> {
  return {
    name,
    hasDefault,
    isCoded,
    defaultValue,
    [KEY_READ](reader) {
      const value = read(reader);
      return (value === undefined && hasDefault ? defaultValue : value) as HasDefault extends true
        ? T
        : T | undefined;
    },
    [KEY_WRITE]: write,
  };
}

function hasDefaultOption<T>(
  options: { readonly default?: T } | undefined,
): options is { readonly default: T } {
  return (
    options !== undefined &&
    Object.prototype.hasOwnProperty.call(options, 'default') &&
    options.default !== undefined
  );
}

function primitiveKey<T, DefaultInput = T>(
  readRaw: (reader: KeyValueReader, key: string) => T | undefined,
  writeRaw: (writer: KeyValueWriter, key: string, value: T, options?: WriteOptions) => boolean,
  normalizeDefault: (d: DefaultInput) => T = (d) => d as unknown as T,
): PrimitiveKeyFactory<T, DefaultInput> {
  function factory(name: string, options?: { readonly default?: DefaultInput }) {
    const hasDef = hasDefaultOption(options);
    return makeKey<T, boolean, false>(
      name,
      hasDef,
      false,
      hasDef ? normalizeDefault(options.default) : undefined,
      (r) => readRaw(r, name),
      (w, v, o) => writeRaw(w, name, v, o),
    );
  }
  return factory as PrimitiveKeyFactory<T, DefaultInput>;
}

function jsonKey<T>(
  name: string,
  options: SchemaJsonKeyOptions<T> & { readonly default: T },
): MMKVKey<T, true, true>;
function jsonKey<T>(name: string, options: SchemaJsonKeyOptions<T>): MMKVKey<T, false, true>;
function jsonKey<T>(
  name: string,
  options: JsonKeyOptions<T> & { readonly default: T },
): MMKVKey<T, true, true>;
function jsonKey<T>(name: string, options?: JsonKeyOptions<T>): MMKVKey<T, false, true>;
function jsonKey<T>(
  name: string,
  options?: SchemaJsonKeyOptions<T> | JsonKeyOptions<T>,
): MMKVKey<T, boolean, true> {
  const hasDef = hasDefaultOption(options);
  return makeKey<T, boolean, true>(
    name,
    hasDef,
    true,
    hasDef ? options.default : undefined,
    (r) => {
      const raw = r.getString(name);
      return raw === undefined ? undefined : decodeJsonString<T>(raw, options);
    },
    (w, value, writeOptions) => w.setString(name, encodeJsonValue(value, options?.replacer), writeOptions),
  );
}

function codedKey<T, S extends 'string' | 'bytes' = 'string'>(
  name: string,
  options: CodedKeyOptions<T, S> & { readonly default: T },
): MMKVKey<T, true, true>;
function codedKey<T, S extends 'string' | 'bytes' = 'string'>(
  name: string,
  options: CodedKeyOptions<T, S>,
): MMKVKey<T, false, true>;
function codedKey<T, S extends 'string' | 'bytes' = 'string'>(
  name: string,
  options: CodedKeyOptions<T, S>,
): MMKVKey<T, boolean, true> {
  const hasDef = hasDefaultOption(options);
  const storage = options.storage ?? 'string';
  return makeKey<T, boolean, true>(
    name,
    hasDef,
    true,
    hasDef ? options.default : undefined,
    (r) => {
      const raw = storage === 'bytes' ? r.getBytes(name) : r.getString(name);
      return raw === undefined ? undefined : (options.decode as (raw: unknown) => T)(raw);
    },
    (w, value, writeOptions) => {
      const encoded = (options.encode as (v: T) => unknown)(value);
      return storage === 'bytes'
        ? w.setBytes(name, encoded as Uint8Array, writeOptions)
        : w.setString(name, encoded as string, writeOptions);
    },
  );
}

/** Factory for typed keys that pair a key name with its wire type or codec. */
export const Key = {
  boolean: primitiveKey<boolean>((r, k) => r.getBoolean(k), (w, k, v, o) => w.setBoolean(k, v, o)),
  int32: primitiveKey<number>((r, k) => r.getInt32(k), (w, k, v, o) => w.setInt32(k, v, o)),
  uint32: primitiveKey<number>((r, k) => r.getUint32(k), (w, k, v, o) => w.setUint32(k, v, o)),
  int64: primitiveKey<bigint>((r, k) => r.getInt64(k), (w, k, v, o) => w.setInt64(k, v, o)),
  uint64: primitiveKey<bigint>((r, k) => r.getUint64(k), (w, k, v, o) => w.setUint64(k, v, o)),
  float: primitiveKey<number>((r, k) => r.getFloat(k), (w, k, v, o) => w.setFloat(k, v, o)),
  double: primitiveKey<number>((r, k) => r.getDouble(k), (w, k, v, o) => w.setDouble(k, v, o)),
  string: primitiveKey<string>((r, k) => r.getString(k), (w, k, v, o) => w.setString(k, v, o)),
  bytes: primitiveKey<Uint8Array>((r, k) => r.getBytes(k), (w, k, v, o) => w.setBytes(k, v, o)),
  strings: primitiveKey<string[], readonly string[]>(
    (r, k) => r.getStrings(k),
    (w, k, v, o) => w.setStrings(k, v, o),
    (d) => [...d],
  ),
  json: jsonKey,
  coded: codedKey,
} as const;
