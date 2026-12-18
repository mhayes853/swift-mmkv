/// Writes the value of one key of an ``MMKVStore``, in whichever encoding the caller names.
///
/// A writer is handed to ``MMKVValue/write(to:)`` and cannot outlive that call. Every method
/// returns whether the value was stored. A write fails when the key is empty, the store is
/// read-only, or the pair is larger than the store's item size limit.
public struct MMKVValueWriter: ~Copyable, ~Escapable {
  private let instance: StoreInstance
  private let key: String
  private let expiresInSeconds: UInt32

  @_lifetime(immortal)
  fileprivate init(instance: StoreInstance, key: String, expiresInSeconds: UInt32) {
    self.instance = instance
    self.key = key
    self.expiresInSeconds = expiresInSeconds
  }

  /// Stores a Boolean.
  public mutating func set(_ value: Bool) -> Bool {
    self.instance.set(.bool(value), forKey: self.key, expiresInSeconds: self.expiresInSeconds)
  }

  /// Stores a signed 32-bit integer.
  public mutating func set(_ value: Int32) -> Bool {
    self.instance.set(.int32(value), forKey: self.key, expiresInSeconds: self.expiresInSeconds)
  }

  /// Stores an unsigned 32-bit integer.
  public mutating func set(_ value: UInt32) -> Bool {
    self.instance.set(.uint32(value), forKey: self.key, expiresInSeconds: self.expiresInSeconds)
  }

  /// Stores a signed 64-bit integer.
  public mutating func set(_ value: Int64) -> Bool {
    self.instance.set(.int64(value), forKey: self.key, expiresInSeconds: self.expiresInSeconds)
  }

  /// Stores an unsigned 64-bit integer.
  public mutating func set(_ value: UInt64) -> Bool {
    self.instance.set(.uint64(value), forKey: self.key, expiresInSeconds: self.expiresInSeconds)
  }

  /// Stores an `Int` as a signed 64-bit integer.
  @inlinable
  public mutating func set(_ value: Int) -> Bool {
    self.set(Int64(value))
  }

  /// Stores a `UInt` as an unsigned 64-bit integer.
  @inlinable
  public mutating func set(_ value: UInt) -> Bool {
    self.set(UInt64(value))
  }

  /// Stores a single-precision floating-point number.
  public mutating func set(_ value: Float) -> Bool {
    self.instance.set(.float(value), forKey: self.key, expiresInSeconds: self.expiresInSeconds)
  }

  /// Stores a double-precision floating-point number, which is how JavaScript numbers are
  /// stored.
  public mutating func set(_ value: Double) -> Bool {
    self.instance.set(.double(value), forKey: self.key, expiresInSeconds: self.expiresInSeconds)
  }

  /// Stores an integer as a `Double`, which is how JavaScript stores every number.
  ///
  /// - Returns: Whether the value was stored. An integer that a `Double` cannot hold exactly,
  ///   which starts beyond 2 to the power of 53, is not stored.
  @inlinable
  public mutating func set<I: BinaryInteger>(number value: I) -> Bool {
    guard let double = Double(exactly: value) else { return false }
    return self.set(double)
  }

  /// Stores a string as UTF-8.
  public mutating func set(_ value: String) -> Bool {
    var value = value
    return value.withUTF8 { utf8 in
      self.instance.set(
        .bytes(UnsafeRawBufferPointer(utf8)),
        forKey: self.key,
        expiresInSeconds: self.expiresInSeconds
      )
    }
  }

  /// Stores a list of strings.
  public mutating func set(_ value: [String]) -> Bool {
    self.instance.set(.strings(value), forKey: self.key, expiresInSeconds: self.expiresInSeconds)
  }

  /// Stores raw bytes, which MMKV copies into its file before this returns.
  ///
  /// Bytes that are valid UTF-8 read back as a string, because MMKV stores the two the same way.
  public mutating func set(bytes: RawSpan) -> Bool {
    bytes.withUnsafeBytes { buffer in
      self.instance.set(
        .bytes(buffer),
        forKey: self.key,
        expiresInSeconds: self.expiresInSeconds
      )
    }
  }

  /// Stores the raw bytes in `unsafeBytes`, which MMKV copies into its file before this
  /// returns.
  public mutating func set(unsafeBytes: UnsafeRawBufferPointer) -> Bool {
    self.set(bytes: RawSpan(_unsafeBytes: unsafeBytes))
  }
}

extension StoreInstance {
  /// Stores `value` under `key` by handing it a writer for that key.
  @inline(__always)
  func set<V: MMKVValue>(_ value: V, forKey key: String, expiresInSeconds: UInt32) -> Bool {
    var writer = MMKVValueWriter(instance: self, key: key, expiresInSeconds: expiresInSeconds)
    return value.write(to: &writer)
  }
}
