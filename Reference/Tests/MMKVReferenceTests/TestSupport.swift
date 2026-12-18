import Foundation
import MMKVReference
import SwiftMMKV
import Testing

// MARK: - Cores

/// One of the two things these tests hold against each other: MMKV's C++ core, and the library.
enum Core: String, Sendable, CaseIterable, CustomStringConvertible {
  /// MMKV's own core, through ``ReferenceStore``.
  case cxx
  /// The library, through ``MMKVStore``.
  case swift

  var other: Core {
    self == .cxx ? .swift : .cxx
  }

  var description: String {
    self == .cxx ? "C++" : "Swift"
  }
}

/// A key for either core.
struct TestEncryption: Sendable, Hashable, CustomStringConvertible {
  var key: String
  var isAES256: Bool

  static func aes128(key: String) -> Self { Self(key: key, isAES256: false) }
  static func aes256(key: String) -> Self { Self(key: key, isAES256: true) }

  var reference: ReferenceStore.Encryption {
    self.isAES256 ? .aes256(key: self.key) : .aes128(key: self.key)
  }

  var library: MMKVConfiguration.Encryption {
    self.isAES256 ? .aes256(key: self.key) : .aes128(key: self.key)
  }

  var description: String {
    "\(self.isAES256 ? "AES-256" : "AES-128") (\(self.key.utf8.count) byte key)"
  }
}

// MARK: - Stores

/// A directory that is unique to one test, so that tests never share a store.
func temporaryRootDirectory() -> String {
  let directory = FileManager.default.temporaryDirectory
    .appendingPathComponent("swift-mmkv-reference-tests")
    .appendingPathComponent(UUID().uuidString)
  try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  return directory.path
}

func makeReferenceStore(
  id: String,
  rootDirectory: String,
  isMultiProcess: Bool = false,
  encryption: TestEncryption? = nil,
  expectedCapacity: Int = 0,
  compareBeforeSet: Bool = false,
  itemSizeLimit: Int? = nil
) throws -> ReferenceStore {
  var configuration = ReferenceStore.Configuration(id: id, directory: rootDirectory)
  configuration.isMultiProcess = isMultiProcess
  configuration.encryption = encryption?.reference
  configuration.expectedCapacity = expectedCapacity
  configuration.compareBeforeSet = compareBeforeSet
  configuration.itemSizeLimit = itemSizeLimit ?? 0
  return try ReferenceStore(configuration)
}

func makeLibraryStore(
  id: String,
  rootDirectory: String,
  isMultiProcess: Bool = false,
  encryption: TestEncryption? = nil,
  expectedCapacity: Int = 0,
  compareBeforeSet: Bool = false,
  itemSizeLimit: Int? = nil,
  externalChanges: MMKVConfiguration.ExternalChanges = .default
) throws -> MMKVStore {
  try MMKVStore(
    MMKVConfiguration(
      id: MMKVStore.ID(rawValue: id),
      directory: MMKVDirectory(path: rootDirectory),
      mode: isMultiProcess ? .multiProcess : .singleProcess,
      encryption: encryption?.library,
      expectedCapacity: expectedCapacity,
      compareBeforeSet: compareBeforeSet,
      itemSizeLimit: itemSizeLimit,
      externalChanges: externalChanges
    )
  )
}

/// Opens a store of one core. The two cores keep their instances apart, so one of each over the
/// same files behave towards each other the way two processes would.
func makeStore(
  id: String,
  rootDirectory: String = temporaryRootDirectory(),
  isMultiProcess: Bool = false,
  encryption: TestEncryption? = nil,
  expectedCapacity: Int = 0,
  compareBeforeSet: Bool = false,
  itemSizeLimit: Int? = nil,
  core: Core
) throws -> TestStore {
  switch core {
  case .cxx:
    TestStore(
      .cxx(
        try makeReferenceStore(
          id: id,
          rootDirectory: rootDirectory,
          isMultiProcess: isMultiProcess,
          encryption: encryption,
          expectedCapacity: expectedCapacity,
          compareBeforeSet: compareBeforeSet,
          itemSizeLimit: itemSizeLimit
        )
      )
    )
  case .swift:
    TestStore(
      .swift(
        try makeLibraryStore(
          id: id,
          rootDirectory: rootDirectory,
          isMultiProcess: isMultiProcess,
          encryption: encryption,
          expectedCapacity: expectedCapacity,
          compareBeforeSet: compareBeforeSet,
          itemSizeLimit: itemSizeLimit
        )
      )
    )
  }
}

/// Copies the two files of the store `id` in `rootDirectory` to `newID`, for an instance of its
/// own over the store's contents as they are now.
func copyStoreFiles(id: String, to newID: String, in rootDirectory: String) throws {
  for suffix in ["", ".crc"] {
    try FileManager.default.copyItem(
      atPath: "\(rootDirectory)/\(id)\(suffix)",
      toPath: "\(rootDirectory)/\(newID)\(suffix)"
    )
  }
}

/// A store of either core, with the operations both have.
final class TestStore: Sendable {
  enum Backing: Sendable {
    case cxx(ReferenceStore)
    case swift(MMKVStore)
  }

  let backing: Backing

  init(_ backing: Backing) {
    self.backing = backing
  }

  var core: Core {
    switch self.backing {
    case .cxx: .cxx
    case .swift: .swift
    }
  }

  @discardableResult
  func set(_ value: TestValue, forKey key: String) -> Bool {
    switch (self.backing, value) {
    case (.cxx(let store), .bool(let value)): store.set(value, forKey: key)
    case (.cxx(let store), .int32(let value)): store.set(value, forKey: key)
    case (.cxx(let store), .uint32(let value)): store.set(value, forKey: key)
    case (.cxx(let store), .int64(let value)): store.set(value, forKey: key)
    case (.cxx(let store), .uint64(let value)): store.set(value, forKey: key)
    case (.cxx(let store), .float(let value)): store.set(value, forKey: key)
    case (.cxx(let store), .double(let value)): store.set(value, forKey: key)
    case (.cxx(let store), .string(let value)): store.set(value, forKey: key)
    case (.cxx(let store), .bytes(let value)): store.set(bytes: value, forKey: key)
    case (.cxx(let store), .strings(let value)): store.set(value, forKey: key)
    case (.swift(let store), .bool(let value)): store.set(value, forKey: key)
    case (.swift(let store), .int32(let value)): store.set(value, forKey: key)
    case (.swift(let store), .uint32(let value)): store.set(value, forKey: key)
    case (.swift(let store), .int64(let value)): store.set(value, forKey: key)
    case (.swift(let store), .uint64(let value)): store.set(value, forKey: key)
    case (.swift(let store), .float(let value)): store.set(value, forKey: key)
    case (.swift(let store), .double(let value)): store.set(value, forKey: key)
    case (.swift(let store), .string(let value)): store.set(value, forKey: key)
    case (.swift(let store), .bytes(let value)): store.set(value, forKey: key)
    case (.swift(let store), .strings(let value)): store.set(value, forKey: key)
    }
  }

  /// Reads `key` as the kind of value `value` is.
  func value(like value: TestValue, forKey key: String) -> TestValue? {
    switch (self.backing, value) {
    case (.cxx(let store), .bool): store.bool(forKey: key).map(TestValue.bool)
    case (.cxx(let store), .int32): store.int32(forKey: key).map(TestValue.int32)
    case (.cxx(let store), .uint32): store.uint32(forKey: key).map(TestValue.uint32)
    case (.cxx(let store), .int64): store.int64(forKey: key).map(TestValue.int64)
    case (.cxx(let store), .uint64): store.uint64(forKey: key).map(TestValue.uint64)
    case (.cxx(let store), .float): store.float(forKey: key).map(TestValue.float)
    case (.cxx(let store), .double): store.double(forKey: key).map(TestValue.double)
    case (.cxx(let store), .string): store.string(forKey: key).map(TestValue.string)
    case (.cxx(let store), .bytes): store.bytes(forKey: key).map(TestValue.bytes)
    case (.cxx(let store), .strings): store.strings(forKey: key).map(TestValue.strings)
    case (.swift(let store), .bool): store.value(forKey: key, as: Bool.self).map(TestValue.bool)
    case (.swift(let store), .int32):
      store.value(forKey: key, as: Int32.self).map(TestValue.int32)
    case (.swift(let store), .uint32):
      store.value(forKey: key, as: UInt32.self).map(TestValue.uint32)
    case (.swift(let store), .int64):
      store.value(forKey: key, as: Int64.self).map(TestValue.int64)
    case (.swift(let store), .uint64):
      store.value(forKey: key, as: UInt64.self).map(TestValue.uint64)
    case (.swift(let store), .float):
      store.value(forKey: key, as: Float.self).map(TestValue.float)
    case (.swift(let store), .double):
      store.value(forKey: key, as: Double.self).map(TestValue.double)
    case (.swift(let store), .string):
      store.value(forKey: key, as: String.self).map(TestValue.string)
    case (.swift(let store), .bytes):
      store.value(forKey: key, as: [UInt8].self).map(TestValue.bytes)
    case (.swift(let store), .strings):
      store.value(forKey: key, as: [String].self).map(TestValue.strings)
    }
  }

  var keys: Set<String> {
    switch self.backing {
    case .cxx(let store): store.keys
    case .swift(let store): store.keys
    }
  }

  var count: Int {
    switch self.backing {
    case .cxx(let store): store.count
    case .swift(let store): store.count
    }
  }

  /// - Returns: What the core says of the removal.
  @discardableResult
  func removeValue(forKey key: String) -> Bool {
    switch self.backing {
    case .cxx(let store): store.remove(key)
    case .swift(let store): store.removeValue(forKey: key)
    }
  }

  func removeValues(forKeys keys: [String]) {
    switch self.backing {
    case .cxx(let store): store.remove(keys)
    case .swift(let store): store.removeValues(forKeys: keys)
    }
  }

  func removeAll(keepingCapacity: Bool = false) {
    switch self.backing {
    case .cxx(let store): store.removeAll(keepingCapacity: keepingCapacity)
    case .swift(let store): store.removeAll(keepingCapacity: keepingCapacity)
    }
  }

  func trim() {
    switch self.backing {
    case .cxx(let store): store.trim()
    case .swift(let store): store.trim()
    }
  }

  func sync() {
    switch self.backing {
    case .cxx(let store): store.sync()
    case .swift(let store): store.sync()
    }
  }

  /// The size of the data file.
  var byteSize: Int {
    switch self.backing {
    case .cxx(let store): store.totalSize
    case .swift(let store): store.byteSize
    }
  }

  /// The number of bytes of data in the file.
  var usedByteSize: Int {
    switch self.backing {
    case .cxx(let store): store.actualSize
    case .swift(let store): store.usedByteSize
    }
  }

  func checkForExternalChanges() {
    switch self.backing {
    case .cxx(let store): store.checkContentChanged()
    case .swift(let store): store.checkForExternalChanges()
    }
  }

  struct RekeyFailure: Error {}

  func rekey(_ encryption: TestEncryption?) throws {
    switch self.backing {
    case .cxx(let store):
      guard store.rekey(encryption?.reference) else { throw RekeyFailure() }
    case .swift(let store): try store.rekey(encryption?.library)
    }
  }

  /// Runs `body` with the store's lock held, and for a multi-process store its file lock.
  func withExclusiveLock(_ body: () -> Void) {
    switch self.backing {
    case .cxx(let store): store.withLock(body)
    case .swift(let store): store.withExclusiveLock { _ in body() }
    }
  }
}

// MARK: - Values

enum TestValue: Equatable, Sendable, CustomStringConvertible {
  case bool(Bool)
  case int32(Int32)
  case uint32(UInt32)
  case int64(Int64)
  case uint64(UInt64)
  case float(Float)
  case double(Double)
  case string(String)
  case bytes([UInt8])
  case strings([String])

  static func random(using generator: inout SplitMix64) -> TestValue {
    func string() -> String {
      let length = [0, 1, 10, 100, 300, 3_000][Int.random(in: 0..<6, using: &generator)]
      let scalars = ["a", "é", "✨", "\u{0}", "z"]
      return String((0..<length).map { _ in Character(scalars.randomElement(using: &generator)!) })
    }
    switch Int.random(in: 0..<10, using: &generator) {
    case 0: return .bool(.random(using: &generator))
    case 1: return .int32(.random(in: .min ... .max, using: &generator))
    case 2: return .uint32(.random(in: .min ... .max, using: &generator))
    case 3: return .int64(.random(in: .min ... .max, using: &generator))
    case 4: return .uint64(.random(in: .min ... .max, using: &generator))
    case 5: return .float(Float(Int.random(in: -1_000...1_000, using: &generator)) / 7)
    case 6: return .double(Double(Int.random(in: -1_000_000...1_000_000, using: &generator)) / 3)
    case 7: return .string(string())
    case 8:
      let count = [0, 5, 200, 5_000][Int.random(in: 0..<4, using: &generator)]
      return .bytes((0..<count).map { _ in .random(in: .min ... .max, using: &generator) })
    default:
      return .strings((0..<Int.random(in: 0..<4, using: &generator)).map { _ in string() })
    }
  }

  var description: String {
    switch self {
    case .bool(let value): "bool(\(value))"
    case .int32(let value): "int32(\(value))"
    case .uint32(let value): "uint32(\(value))"
    case .int64(let value): "int64(\(value))"
    case .uint64(let value): "uint64(\(value))"
    case .float(let value): "float(\(value))"
    case .double(let value): "double(\(value))"
    case .string(let value): "string(\(value.utf8.count) bytes)"
    case .bytes(let value): "bytes(\(value.count))"
    case .strings(let value): "strings(\(value.count))"
    }
  }
}

/// Checks that a store holds what a model says it should, read back as the kinds of value the
/// model has.
func expectContents(
  of store: TestStore,
  match model: [String: TestValue],
  _ context: String,
  sourceLocation: SourceLocation = #_sourceLocation
) throws {
  try #require(
    store.keys == Set(model.keys),
    "keys differ: \(context)",
    sourceLocation: sourceLocation
  )
  #expect(store.count == model.count, "count differs: \(context)", sourceLocation: sourceLocation)
  for (key, value) in model {
    #expect(
      store.value(like: value, forKey: key) == value,
      "\(key): \(context)",
      sourceLocation: sourceLocation
    )
  }
}

// MARK: - Changes

/// One part of a ``MMKVStore/ChangeBatch``, in a form that can be compared.
enum Change: Hashable, Sendable {
  case key(String)
  case externalKey(String)
  case wholeStore(MMKVStore.ChangeBatch.WholeStoreReason)
}

/// Collects the changes a store of the library reports.
final class ChangeRecorder: Sendable {
  private let changes = NSLock()
  nonisolated(unsafe) private var recorded = [[Change]]()

  /// The changes of every batch, one after another.
  var all: [Change] {
    self.changes.withLock { self.recorded.flatMap { $0 } }
  }

  /// The changes of each batch.
  var batches: [[Change]] {
    self.changes.withLock { self.recorded }
  }

  func record(_ batch: MMKVStore.ChangeBatch) {
    let changes: [Change] =
      switch batch.kind {
      case .localKeys(let keys): keys.map(Change.key)
      case .externalKeys(let keys): keys.map(Change.externalKey)
      case .wholeStore(let reason): [.wholeStore(reason)]
      }
    self.changes.withLock { self.recorded.append(changes) }
  }
}

// MARK: - Randomness

/// A small seeded generator, so that failures reproduce.
struct SplitMix64: RandomNumberGenerator {
  private var state: UInt64

  init(seed: UInt64) {
    self.state = seed
  }

  mutating func next() -> UInt64 {
    self.state &+= 0x9E37_79B9_7F4A_7C15
    var z = self.state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
}
