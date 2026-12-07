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

function makePrimitiveKey<T, HasDefault extends boolean>(
  name: string,
  hasDefault: HasDefault,
  defaultValue: HasDefault extends true ? T : undefined,
  readRaw: (reader: KeyValueReader, key: string) => T | undefined,
  writeRaw: (writer: KeyValueWriter, key: string, value: T, options?: WriteOptions) => boolean,
): MMKVKey<T, HasDefault, false> {
  return {
    name,
    hasDefault,
    isCoded: false,
    defaultValue,
    [KEY_READ](reader) {
      const value = readRaw(reader, name);
      if (value === undefined && hasDefault) {
        return defaultValue as HasDefault extends true ? T : T | undefined;
      }
      return value as HasDefault extends true ? T : T | undefined;
    },
    [KEY_WRITE](writer, value, options) {
      return writeRaw(writer, name, value, options);
    },
  };
}

function hasOwnDefault<T>(
  options: { readonly default?: T } | undefined,
): options is { readonly default: T } {
  return options !== undefined && Object.prototype.hasOwnProperty.call(options, 'default') && options.default !== undefined;
}

function booleanKey(name: string): MMKVKey<boolean, false, false>;
function booleanKey(name: string, options: { readonly default: boolean }): MMKVKey<boolean, true, false>;
function booleanKey(name: string, options?: { readonly default?: boolean }) {
  if (hasOwnDefault(options)) {
    return makePrimitiveKey(name, true, options.default, (r, k) => r.getBoolean(k), (w, k, v, o) => w.setBoolean(k, v, o));
  }
  return makePrimitiveKey(name, false, undefined, (r, k) => r.getBoolean(k), (w, k, v, o) => w.setBoolean(k, v, o));
}

function int32Key(name: string): MMKVKey<number, false, false>;
function int32Key(name: string, options: { readonly default: number }): MMKVKey<number, true, false>;
function int32Key(name: string, options?: { readonly default?: number }) {
  if (hasOwnDefault(options)) {
    return makePrimitiveKey(name, true, options.default, (r, k) => r.getInt32(k), (w, k, v, o) => w.setInt32(k, v, o));
  }
  return makePrimitiveKey(name, false, undefined, (r, k) => r.getInt32(k), (w, k, v, o) => w.setInt32(k, v, o));
}

function uint32Key(name: string): MMKVKey<number, false, false>;
function uint32Key(name: string, options: { readonly default: number }): MMKVKey<number, true, false>;
function uint32Key(name: string, options?: { readonly default?: number }) {
  if (hasOwnDefault(options)) {
    return makePrimitiveKey(name, true, options.default, (r, k) => r.getUint32(k), (w, k, v, o) => w.setUint32(k, v, o));
  }
  return makePrimitiveKey(name, false, undefined, (r, k) => r.getUint32(k), (w, k, v, o) => w.setUint32(k, v, o));
}

function int64Key(name: string): MMKVKey<bigint, false, false>;
function int64Key(name: string, options: { readonly default: bigint }): MMKVKey<bigint, true, false>;
function int64Key(name: string, options?: { readonly default?: bigint }) {
  if (hasOwnDefault(options)) {
    return makePrimitiveKey(name, true, options.default, (r, k) => r.getInt64(k), (w, k, v, o) => w.setInt64(k, v, o));
  }
  return makePrimitiveKey(name, false, undefined, (r, k) => r.getInt64(k), (w, k, v, o) => w.setInt64(k, v, o));
}

function uint64Key(name: string): MMKVKey<bigint, false, false>;
function uint64Key(name: string, options: { readonly default: bigint }): MMKVKey<bigint, true, false>;
function uint64Key(name: string, options?: { readonly default?: bigint }) {
  if (hasOwnDefault(options)) {
    return makePrimitiveKey(name, true, options.default, (r, k) => r.getUint64(k), (w, k, v, o) => w.setUint64(k, v, o));
  }
  return makePrimitiveKey(name, false, undefined, (r, k) => r.getUint64(k), (w, k, v, o) => w.setUint64(k, v, o));
}

function floatKey(name: string): MMKVKey<number, false, false>;
function floatKey(name: string, options: { readonly default: number }): MMKVKey<number, true, false>;
function floatKey(name: string, options?: { readonly default?: number }) {
  if (hasOwnDefault(options)) {
    return makePrimitiveKey(name, true, options.default, (r, k) => r.getFloat(k), (w, k, v, o) => w.setFloat(k, v, o));
  }
  return makePrimitiveKey(name, false, undefined, (r, k) => r.getFloat(k), (w, k, v, o) => w.setFloat(k, v, o));
}

function doubleKey(name: string): MMKVKey<number, false, false>;
function doubleKey(name: string, options: { readonly default: number }): MMKVKey<number, true, false>;
function doubleKey(name: string, options?: { readonly default?: number }) {
  if (hasOwnDefault(options)) {
    return makePrimitiveKey(name, true, options.default, (r, k) => r.getDouble(k), (w, k, v, o) => w.setDouble(k, v, o));
  }
  return makePrimitiveKey(name, false, undefined, (r, k) => r.getDouble(k), (w, k, v, o) => w.setDouble(k, v, o));
}

function stringKey(name: string): MMKVKey<string, false, false>;
function stringKey(name: string, options: { readonly default: string }): MMKVKey<string, true, false>;
function stringKey(name: string, options?: { readonly default?: string }) {
  if (hasOwnDefault(options)) {
    return makePrimitiveKey(name, true, options.default, (r, k) => r.getString(k), (w, k, v, o) => w.setString(k, v, o));
  }
  return makePrimitiveKey(name, false, undefined, (r, k) => r.getString(k), (w, k, v, o) => w.setString(k, v, o));
}

function bytesKey(name: string): MMKVKey<Uint8Array, false, false>;
function bytesKey(name: string, options: { readonly default: Uint8Array }): MMKVKey<Uint8Array, true, false>;
function bytesKey(name: string, options?: { readonly default?: Uint8Array }) {
  if (hasOwnDefault(options)) {
    return makePrimitiveKey(name, true, options.default, (r, k) => r.getBytes(k), (w, k, v, o) => w.setBytes(k, v, o));
  }
  return makePrimitiveKey(name, false, undefined, (r, k) => r.getBytes(k), (w, k, v, o) => w.setBytes(k, v, o));
}

function stringsKey(name: string): MMKVKey<string[], false, false>;
function stringsKey(
  name: string,
  options: { readonly default: readonly string[] },
): MMKVKey<string[], true, false>;
function stringsKey(name: string, options?: { readonly default?: readonly string[] }) {
  if (hasOwnDefault(options)) {
    const def = [...options.default];
    return makePrimitiveKey(
      name,
      true,
      def,
      (r, k) => r.getStrings(k),
      (w, k, v, o) => w.setStrings(k, v, o),
    );
  }
  return makePrimitiveKey(
    name,
    false,
    undefined,
    (r, k) => r.getStrings(k),
    (w, k, v, o) => w.setStrings(k, v, o),
  );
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
  const hasDef = hasOwnDefault(options);
  const def = hasDef ? options.default : undefined;
  return {
    name,
    hasDefault: hasDef,
    isCoded: true,
    defaultValue: def as T,
    [KEY_READ](reader) {
      const raw = reader.getString(name);
      if (raw === undefined) {
        return (hasDef ? def : undefined) as T;
      }
      return decodeJsonString<T>(raw, options);
    },
    [KEY_WRITE](writer, value, writeOptions) {
      const encoded = encodeJsonValue(value, options?.replacer);
      return writer.setString(name, encoded, writeOptions);
    },
  };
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
  const hasDef = hasOwnDefault(options);
  const def = hasDef ? options.default : undefined;
  const storage = options.storage ?? 'string';

  return {
    name,
    hasDefault: hasDef,
    isCoded: true,
    defaultValue: def as T,
    [KEY_READ](reader) {
      if (storage === 'bytes') {
        const raw = reader.getBytes(name);
        if (raw === undefined) {
          return (hasDef ? def : undefined) as T;
        }
        return (options.decode as (raw: Uint8Array) => T)(raw);
      }
      const raw = reader.getString(name);
      if (raw === undefined) {
        return (hasDef ? def : undefined) as T;
      }
      return (options.decode as (raw: string) => T)(raw);
    },
    [KEY_WRITE](writer, value, writeOptions) {
      if (storage === 'bytes') {
        const encoded = (options.encode as (v: T) => Uint8Array)(value);
        return writer.setBytes(name, encoded, writeOptions);
      }
      const encoded = (options.encode as (v: T) => string)(value);
      return writer.setString(name, encoded, writeOptions);
    },
  };
}

/** Factory for typed keys that pair a key name with its wire type or codec. */
export const Key = {
  boolean: booleanKey,
  int32: int32Key,
  uint32: uint32Key,
  int64: int64Key,
  uint64: uint64Key,
  float: floatKey,
  double: doubleKey,
  string: stringKey,
  bytes: bytesKey,
  strings: stringsKey,
  json: jsonKey,
  coded: codedKey,
} as const;
