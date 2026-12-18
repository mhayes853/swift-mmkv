import MMKVReference
import SwiftMMKV

/// What the benchmarks do to a store, so that every scenario runs the same code against the
/// library and against MMKV's C++ core.
///
/// The library is measured through its public API, as an app uses it, and the C++ core through
/// its C interface, with nothing of the library's in between.
protocol BenchmarkStore: AnyObject, Sendable {
  /// The suffix of this core's benchmarks: `<scenario>/<name>`.
  static var name: String { get }

  static func open(
    id: String,
    rootDirectory: String,
    isMultiProcess: Bool,
    encryptionKey: String?
  ) throws -> Self

  func write(_ value: Int32, forKey key: String)
  func write(_ value: Double, forKey key: String)
  func write(_ value: String, forKey key: String)
  func readInt32(forKey key: String) -> Int32?
  func readDouble(forKey key: String) -> Double?
  func readString(forKey key: String) -> String?
  var allKeys: Set<String> { get }
  var keyCount: Int { get }
  func clear(keepingCapacity: Bool)
  func flush()
}

extension MMKVStore: BenchmarkStore {
  static var name: String { "swift" }

  static func open(
    id: String,
    rootDirectory: String,
    isMultiProcess: Bool,
    encryptionKey: String?
  ) throws -> Self {
    try Self(
      MMKVConfiguration(
        id: MMKVStore.ID(rawValue: id),
        directory: MMKVDirectory(path: rootDirectory),
        mode: isMultiProcess ? .multiProcess : .singleProcess,
        encryption: encryptionKey.map { .aes128(key: $0) }
      )
    )
  }

  func write(_ value: Int32, forKey key: String) { self.set(value, forKey: key) }
  func write(_ value: Double, forKey key: String) { self.set(value, forKey: key) }
  func write(_ value: String, forKey key: String) { self.set(value, forKey: key) }
  func readInt32(forKey key: String) -> Int32? { self.value(forKey: key, as: Int32.self) }
  func readDouble(forKey key: String) -> Double? { self.value(forKey: key, as: Double.self) }
  func readString(forKey key: String) -> String? { self.value(forKey: key, as: String.self) }
  var allKeys: Set<String> { self.keys }
  var keyCount: Int { self.count }
  func clear(keepingCapacity: Bool) { self.removeAll(keepingCapacity: keepingCapacity) }
  func flush() { self.sync() }
}

extension ReferenceStore: BenchmarkStore {
  static var name: String { "cxx" }

  static func open(
    id: String,
    rootDirectory: String,
    isMultiProcess: Bool,
    encryptionKey: String?
  ) throws -> Self {
    try Self(
      id: id,
      directory: rootDirectory,
      isMultiProcess: isMultiProcess,
      encryption: encryptionKey.map { .aes128(key: $0) }
    )
  }

  func write(_ value: Int32, forKey key: String) { self.set(value, forKey: key) }
  func write(_ value: Double, forKey key: String) { self.set(value, forKey: key) }
  func write(_ value: String, forKey key: String) { self.set(value, forKey: key) }
  func readInt32(forKey key: String) -> Int32? { self.int32(forKey: key) }
  func readDouble(forKey key: String) -> Double? { self.double(forKey: key) }
  func readString(forKey key: String) -> String? { self.string(forKey: key) }
  var allKeys: Set<String> { self.keys }
  var keyCount: Int { self.count }
  func clear(keepingCapacity: Bool) { self.removeAll(keepingCapacity: keepingCapacity) }
  func flush() { self.sync() }
}
