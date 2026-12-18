import Foundation
import MMKVReference
import SwiftMMKV
import Testing

// Holds the library to MMKV's C++ core: the same operations give the same results, each reads
// the files the other wrote, and the two share one file the way an app that links
// react-native-mmkv has them do.

@Suite struct DifferentialTests {
  // MARK: - Same operations, same contents

  /// Applies the same random operations to a store of each core, and after every operation
  /// checks that both returned the same and hold what a model says they should. At the end each
  /// core reads the files the other wrote.
  ///
  /// The files are not compared byte for byte: the library writes some records elsewhere than
  /// the C++ core does, to keep the file readable if the process stops part way.
  @Test(arguments: Array(0..<24))
  func `Both Cores Behave The Same And Read Each Other's Files`(seed: Int) throws {
    var generator = SplitMix64(seed: UInt64(seed))
    let configuration = RandomConfiguration(using: &generator)
    let pair = try StorePair(configuration: configuration)
    var model = [String: TestValue]()

    for step in 0..<250 {
      let operation = Operation.random(using: &generator)
      let cxx = operation.apply(to: pair.cxx)
      let swift = operation.apply(to: pair.swift)
      let context = "seed \(seed), step \(step), \(configuration), \(operation)"
      #expect(cxx == swift, "results differ: \(context)")
      operation.apply(to: &model, result: cxx)

      try expectContents(of: pair.cxx, match: model, context + " (C++)")
      try expectContents(of: pair.swift, match: model, context + " (Swift)")
    }

    pair.cxx.sync()
    pair.swift.sync()
    // A copy under another identifier gets an instance of its own.
    try copyStoreFiles(id: "store", to: "copy", in: pair.cxxDirectory)
    try copyStoreFiles(id: "store", to: "copy", in: pair.swiftDirectory)
    try expectContents(
      of: makeStore(id: "copy", rootDirectory: pair.cxxDirectory, core: .swift),
      match: model,
      "seed \(seed), Swift reading what C++ wrote"
    )
    try expectContents(
      of: makeStore(id: "copy", rootDirectory: pair.swiftDirectory, core: .cxx),
      match: model,
      "seed \(seed), C++ reading what Swift wrote"
    )
  }

  // MARK: - Reading each other's files

  @Test(arguments: Core.allCases, [nil] + encryptions)
  func `Each Core Reads What The Other Wrote`(
    writer: Core,
    encryption: TestEncryption?
  ) throws {
    let reader = writer.other
    var generator = SplitMix64(seed: writer == .cxx ? 100 : 200)
    let directory = temporaryRootDirectory()
    let store = try makeStore(
      id: "store",
      rootDirectory: directory,
      encryption: encryption,
      core: writer
    )
    var model = [String: TestValue]()
    for _ in 0..<400 {
      let operation = Operation.random(using: &generator)
      let result = operation.apply(to: store)
      operation.apply(to: &model, result: result)
    }
    store.sync()

    // A copy under another identifier gets an instance of its own.
    try copyStoreFiles(id: "store", to: "copy", in: directory)
    let copy = try makeStore(
      id: "copy",
      rootDirectory: directory,
      encryption: encryption,
      core: reader
    )
    try expectContents(of: copy, match: model, "\(reader) reading what \(writer) wrote")

    // And it can go on writing to them, which the writer can read in turn.
    copy.set(.string("after"), forKey: "k0")
    copy.set(.string(String(repeating: "large", count: 100)), forKey: "k1")
    model["k0"] = .string("after")
    model["k1"] = .string(String(repeating: "large", count: 100))
    try expectContents(of: copy, match: model, "\(reader) writing after \(writer)")
    copy.sync()
    try copyStoreFiles(id: "copy", to: "back", in: directory)
    let back = try makeStore(
      id: "back",
      rootDirectory: directory,
      encryption: encryption,
      core: writer
    )
    try expectContents(of: back, match: model, "\(writer) reading what \(reader) appended")
  }

  /// An encrypted store much larger than the window the library decrypts at a time, with values
  /// both kept in memory and left in the file, overwritten and removed, reads back in both
  /// cores.
  @Test(arguments: Core.allCases)
  func `Each Core Reads A Large Encrypted Store The Other Wrote`(writer: Core) throws {
    let encryption = TestEncryption.aes128(key: "large-store")
    var generator = SplitMix64(seed: writer == .cxx ? 300 : 400)
    let directory = temporaryRootDirectory()
    let store = try makeStore(
      id: "store",
      rootDirectory: directory,
      encryption: encryption,
      core: writer
    )
    var model = [String: TestValue]()
    for index in 0..<6_000 {
      let key = "key-\(Int.random(in: 0..<1_500, using: &generator))"
      if index % 11 == 0 {
        store.removeValue(forKey: key)
        model[key] = nil
        continue
      }
      // Values on both sides of the 256 bytes an encrypted store keeps in memory.
      let length = [1, 40, 250, 300, 2_000][Int.random(in: 0..<5, using: &generator)]
      let value = String(repeating: "\(index % 10)", count: length)
      store.set(.string(value), forKey: key)
      model[key] = .string(value)
    }
    store.sync()
    #expect(store.usedByteSize > 4 << 17, "the data should span several windows")

    for reader in Core.allCases {
      let id = "copy-\(reader.rawValue)"
      try copyStoreFiles(id: "store", to: id, in: directory)
      let copy = try makeStore(
        id: id,
        rootDirectory: directory,
        encryption: encryption,
        core: reader
      )
      try expectContents(of: copy, match: model, "\(reader) reading a large store \(writer) wrote")
    }
  }

  /// Re-encrypting with one core, through every transition, leaves files the other core reads.
  @Test(arguments: Core.allCases)
  func `Each Core Reads What The Other Re-Encrypted`(writer: Core) throws {
    let reader = writer.other
    var generator = SplitMix64(seed: writer == .cxx ? 300 : 400)
    let directory = temporaryRootDirectory()
    let store = try makeStore(id: "store", rootDirectory: directory, core: writer)
    var model = [String: TestValue]()
    for _ in 0..<200 {
      let operation = Operation.random(using: &generator)
      operation.apply(to: &model, result: operation.apply(to: store))
    }
    let transitions: [TestEncryption?] = [
      .aes128(key: "first"), .aes256(key: "second key, longer"), .aes256(key: "third"), nil,
      .aes128(key: "fourth")
    ]
    for (index, encryption) in transitions.enumerated() {
      try store.rekey(encryption)
      // Some writes under the new key, so the file has appended records too.
      store.set(.string("written after rekey \(index)"), forKey: "k2")
      model["k2"] = .string("written after rekey \(index)")
      store.sync()
      let id = "reader-\(index)"
      try copyStoreFiles(id: "store", to: id, in: directory)
      let copy = try makeStore(
        id: id,
        rootDirectory: directory,
        encryption: encryption,
        core: reader
      )
      try expectContents(
        of: copy,
        match: model,
        "\(reader) after \(writer) rekeyed to \(String(describing: encryption))"
      )
    }
  }

  // MARK: - Sharing one file

  /// The situation of an app that links react-native-mmkv: both cores have the same files open
  /// in multi-process mode, and each must see the other's writes.
  @Test(arguments: Array(0..<8), [nil] + encryptions)
  func `Both Cores Share One File In Multi Process Mode`(
    seed: Int,
    encryption: TestEncryption?
  ) throws {
    var generator = SplitMix64(seed: UInt64(1_000 + seed))
    let directory = temporaryRootDirectory()
    let (cxx, swift) = try makeSharedStores(
      id: "shared-\(seed)",
      rootDirectory: directory,
      encryption: encryption
    )
    var model = [String: TestValue]()

    for step in 0..<300 {
      let operation = Operation.random(using: &generator)
      let writer = Bool.random(using: &generator) ? cxx : swift
      let result = operation.apply(to: writer)
      operation.apply(to: &model, result: result)
      let context = "seed \(seed), step \(step), \(operation) through \(writer.core)"
      try expectContents(of: cxx, match: model, context + ", read by C++")
      try expectContents(of: swift, match: model, context + ", read by Swift")
    }
  }

  // The C++ core starts no new sequence when it trims records that are already written back, so
  // another instance keeps mapping the old size and crashes once it appends past the new end.
  @Test func `The C++ Core Sees The Library Shrink A Written Back File`() throws {
    let (cxx, swift) = try makeSharedStores(id: "shrink", rootDirectory: temporaryRootDirectory())
    swift.set(.int64(1), forKey: "kept")
    swift.set(.int64(2), forKey: "removed")
    swift.set(.bytes([UInt8](repeating: 7, count: 200_000)), forKey: "large")
    // Removing several keys writes the records back, so the trim does not do it again.
    swift.removeValues(forKeys: ["large", "removed"])
    let grownSize = cxx.byteSize

    swift.trim()
    #expect(swift.byteSize < grownSize)
    #expect(cxx.byteSize == swift.byteSize)
  }

  // The other way around, the library must notice the shrink itself. Without that, the large
  // write below fits the old mapping and stops the process with SIGBUS.
  @Test func `The Library Survives The C++ Core Shrinking A Written Back File`() throws {
    let (cxx, swift) = try makeSharedStores(id: "shrink", rootDirectory: temporaryRootDirectory())
    cxx.set(.int32(1), forKey: "kept")
    cxx.set(.int64(2), forKey: "removed")
    cxx.set(.bytes([UInt8](repeating: 7, count: 200_000)), forKey: "large")
    cxx.removeValues(forKeys: ["large", "removed"])
    #expect(swift.value(like: .int32(0), forKey: "kept") == .int32(1))

    cxx.trim()
    // The write itself must notice the shrink, so nothing that measures the file comes first.
    let value = TestValue.bytes([UInt8](repeating: 9, count: 100_000))
    #expect(swift.set(value, forKey: "after"))
    #expect(cxx.value(like: value, forKey: "after") == value)
    #expect(cxx.value(like: .int32(0), forKey: "kept") == .int32(1))
    #expect(swift.byteSize == cxx.byteSize)
  }

  @Test func `Each Core Notices The Other's Writes`() throws {
    let directory = temporaryRootDirectory()
    // The C++ core reports a change by identifier alone, so the identifier is this test's own.
    let id = "shared-\(UUID().uuidString)"
    let cxx = try makeReferenceStore(id: id, rootDirectory: directory, isMultiProcess: true)
    let swift = try makeLibraryStore(
      id: id,
      rootDirectory: directory,
      isMultiProcess: true,
      externalChanges: .manual
    )
    let swiftChanges = ChangeRecorder()
    let subscription = swift.subscribe(swiftChanges.record)
    defer { subscription.cancel() }
    _ = cxx.count
    _ = swift.count

    cxx.set(1.0, forKey: "from-cxx")
    swift.checkForExternalChanges()
    #expect(swiftChanges.all == [.externalKey("from-cxx")])
    #expect(swift.value(forKey: "from-cxx", as: Double.self) == 1)

    let noticed = cxx.contentChangeCount
    swift.set(2.0, forKey: "from-swift")
    cxx.checkContentChanged()
    #expect(cxx.contentChangeCount > noticed)
    #expect(cxx.double(forKey: "from-swift") == 2)
  }

  /// The library tells which keys the C++ core changed, from what the C++ core writes to the
  /// files: the records it appends, and the values it leaves after rewriting the whole file.
  @Test(arguments: [nil, TestEncryption.aes128(key: "secret")])
  func `The Library Tells Which Keys The C++ Core Changed`(encryption: TestEncryption?) throws {
    let directory = temporaryRootDirectory()
    let cxx = try makeReferenceStore(
      id: "keys",
      rootDirectory: directory,
      isMultiProcess: true,
      encryption: encryption
    )
    let swift = try makeLibraryStore(
      id: "keys",
      rootDirectory: directory,
      isMultiProcess: true,
      encryption: encryption,
      externalChanges: .manual
    )
    cxx.set("same", forKey: "kept")
    cxx.set("old", forKey: "changed")
    cxx.set("old", forKey: "removed")
    let changes = ChangeRecorder()
    let subscription = swift.subscribe(changes.record)
    defer { subscription.cancel() }

    cxx.set("new", forKey: "appended")
    cxx.remove("kept")
    cxx.set("same", forKey: "kept")
    swift.checkForExternalChanges()
    #expect(changes.batches == [[.externalKey("appended"), .externalKey("kept")]])

    cxx.set("new", forKey: "changed")
    // The C++ core rewrites the whole file to remove several keys.
    cxx.remove(["removed", "absent"])
    swift.checkForExternalChanges()
    #expect(changes.batches.last == [.externalKey("changed"), .externalKey("removed")])
    #expect(swift.value(forKey: "changed", as: String.self) == "new")
  }

  /// A store that watches for other processes' changes hears of the C++ core's without being
  /// asked to check, as it does of react-native-mmkv's in an app.
  @Test func `The Library Detects The C++ Core's Writes Automatically`() async throws {
    let directory = temporaryRootDirectory()
    let cxx = try makeReferenceStore(id: "automatic", rootDirectory: directory, isMultiProcess: true)
    let swift = try makeLibraryStore(
      id: "automatic",
      rootDirectory: directory,
      isMultiProcess: true,
      externalChanges: .polling(every: .milliseconds(10), notifications: false)
    )
    let recorder = ChangeRecorder()
    let subscription = swift.subscribe(recorder.record)
    defer { subscription.cancel() }

    cxx.set("from-react-native", forKey: "token")
    let deadline = ContinuousClock.now + .seconds(3)
    while recorder.all != [.externalKey("token")], ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(recorder.all == [.externalKey("token")])
    #expect(swift.value(forKey: "token", as: String.self) == "from-react-native")
  }

  /// Threads writing through both cores at once, which must exclude each other through the file
  /// lock, lose nothing.
  @Test func `Concurrent Writers Through Both Cores Lose Nothing`() async throws {
    let (cxx, swift) = try makeSharedStores(id: "busy", rootDirectory: temporaryRootDirectory())
    let perWriter = 400
    await withTaskGroup(of: Void.self) { group in
      for store in [cxx, swift] {
        let name = store.core.rawValue
        for writer in 0..<2 {
          group.addTask {
            for index in 0..<perWriter {
              // Long enough values that the file grows and is compacted along the way.
              store.set(
                .string(String(repeating: "\(index)", count: 20)),
                forKey: "\(name)-\(writer)-\(index)"
              )
              if index % 7 == 0 {
                store.removeValue(forKey: "\(name)-\(writer)-\(index)")
              }
            }
          }
        }
        group.addTask {
          // A read-modify-write under the exclusive lock, which must not interleave.
          for _ in 0..<100 {
            store.withExclusiveLock {
              let count =
                if case .int64(let count) = store.value(like: .int64(0), forKey: "counter") {
                  count
                } else {
                  Int64(0)
                }
              store.set(.int64(count + 1), forKey: "counter")
            }
          }
        }
      }
    }
    for store in [cxx, swift] {
      store.checkForExternalChanges()
      #expect(store.value(like: .int64(0), forKey: "counter") == .int64(200))
      for name in Core.allCases.map(\.rawValue) {
        for writer in 0..<2 {
          for index in 0..<perWriter {
            let value = store.value(like: .string(""), forKey: "\(name)-\(writer)-\(index)")
            let expected =
              index % 7 == 0 ? nil : TestValue.string(String(repeating: "\(index)", count: 20))
            #expect(value == expected, "\(name)-\(writer)-\(index)")
          }
        }
      }
    }
  }

  // MARK: - Files and locks

  /// The library looks for a store's files where the C++ core puts them, which for an identifier
  /// that cannot be a file name is under a hash of it.
  @Test(arguments: ["plain", "with/slash", "with:colon"])
  func `The Library Finds A Store Where The C++ Core Writes It`(id: String) throws {
    let root = temporaryRootDirectory()
    let cxx = try makeReferenceStore(id: id, rootDirectory: root)
    cxx.set(true, forKey: "key")
    cxx.sync()
    let directory = MMKVDirectory(path: root)
    #expect(directory.containsStore(id: MMKVStore.ID(rawValue: id)))
    #expect(try directory.stores.count == 1)
    let library = try makeLibraryStore(id: id, rootDirectory: root)
    #expect(library.value(forKey: "key", as: Bool.self) == true)

    // And the other way around.
    let libraryRoot = temporaryRootDirectory()
    try makeLibraryStore(id: id, rootDirectory: libraryRoot).set(true, forKey: "key")
    #expect(ReferenceStore.storageExists(id: id, directory: libraryRoot))
  }

  enum Files: CaseIterable {
    case none, dataOnly, metaOnly, both
  }

  @Test(arguments: Files.allCases, ["plain", "with/slash"])
  func `Both Cores Agree On Whether A Store Exists`(files: Files, id: String) throws {
    let root = try makeFiles(files, id: id)
    #expect(
      MMKVDirectory(path: root).containsStore(id: MMKVStore.ID(rawValue: id))
        == ReferenceStore.storageExists(id: id, directory: root)
    )
  }

  @Test(arguments: Files.allCases, ["plain", "with/slash"])
  func `Both Cores Remove The Same Files`(files: Files, id: String) throws {
    let swiftRoot = try makeFiles(files, id: id)
    let cxxRoot = try makeFiles(files, id: id)
    #expect(
      try MMKVDirectory(path: swiftRoot).removeStore(id: MMKVStore.ID(rawValue: id))
        == ReferenceStore.removeStorage(id: id, directory: cxxRoot)
    )
    for root in [swiftRoot, cxxRoot] {
      #expect(try filePaths(under: root) == [])
    }
  }

  /// The lock the library takes on a multi-process store must be the one the C++ core takes, or
  /// a store shared with react-native-mmkv would not be protected.
  @Test func `Each Core's Exclusive Lock Keeps The Other Out`() throws {
    let (cxx, swift) = try makeSharedStores(id: "locked", rootDirectory: temporaryRootDirectory())
    for (holder, other) in [(cxx, swift), (swift, cxx)] {
      other.set(.bool(true), forKey: "key")
      let didWrite = Flag()
      let isHolding = DispatchSemaphore(value: 0)
      let release = DispatchSemaphore(value: 0)
      let released = DispatchSemaphore(value: 0)
      let written = DispatchSemaphore(value: 0)
      // A thread of its own: the lock belongs to the thread that took it.
      Thread {
        holder.withExclusiveLock {
          isHolding.signal()
          release.wait()
        }
        released.signal()
      }
      .start()
      isHolding.wait()
      Thread {
        other.set(.bool(false), forKey: "key")
        didWrite.set()
        written.signal()
      }
      .start()
      Thread.sleep(forTimeInterval: 0.2)
      #expect(!didWrite.isSet, "\(other.core) wrote while \(holder.core) held the lock")
      release.signal()
      written.wait()
      released.wait()
      #expect(didWrite.isSet)
    }
  }
}

private let encryptions: [TestEncryption?] = [
  .aes128(key: "a key"), .aes256(key: "an AES-256 key, 32 bytes long!!")
]

/// Set once, by one thread, for another to see.
private final class Flag: @unchecked Sendable {
  private let lock = NSLock()
  private var value = false

  var isSet: Bool {
    self.lock.withLock { self.value }
  }

  func set() {
    self.lock.withLock { self.value = true }
  }
}

// MARK: - Operations

/// The settings a sequence of operations runs under.
private struct RandomConfiguration: CustomStringConvertible {
  var compareBeforeSet: Bool
  var itemSizeLimit: Int?
  var expectedCapacity: Int

  init(using generator: inout SplitMix64) {
    self.compareBeforeSet = Bool.random(using: &generator)
    self.itemSizeLimit = Int.random(in: 0..<4, using: &generator) == 0 ? 2_000 : nil
    self.expectedCapacity = [0, 0, 50_000][Int.random(in: 0..<3, using: &generator)]
  }

  var description: String {
    "compareBeforeSet \(self.compareBeforeSet), itemSizeLimit \(self.itemSizeLimit.map(String.init) ?? "none"), expectedCapacity \(self.expectedCapacity)"
  }
}

private enum Operation: CustomStringConvertible {
  case set(String, TestValue)
  case remove(String)
  case removeMany([String])
  case removeAll(keepingCapacity: Bool)
  case trim

  static let keys = (0..<16).map { "k\($0)" } + [String(repeating: "long-key-", count: 40)]

  static func random(using generator: inout SplitMix64) -> Operation {
    func key() -> String { Self.keys.randomElement(using: &generator)! }
    switch Int.random(in: 0..<100, using: &generator) {
    case 0..<70: return .set(key(), .random(using: &generator))
    case 70..<84: return .remove(key())
    case 84..<92:
      return .removeMany((0..<Int.random(in: 0..<5, using: &generator)).map { _ in key() })
    case 92..<95: return .removeAll(keepingCapacity: .random(using: &generator))
    default: return .trim
    }
  }

  /// Applies the operation, returning what the store reported.
  func apply(to store: TestStore) -> Bool? {
    switch self {
    case .set(let key, let value): return store.set(value, forKey: key)
    case .remove(let key): return store.removeValue(forKey: key)
    case .removeMany(let keys): store.removeValues(forKeys: keys)
    case .removeAll(let keepingCapacity): store.removeAll(keepingCapacity: keepingCapacity)
    case .trim: store.trim()
    }
    return nil
  }

  /// Applies the operation to the model of what the store holds.
  func apply(to model: inout [String: TestValue], result: Bool?) {
    switch self {
    case .set(let key, let value):
      if result == true {
        model[key] = value
      }
    case .remove(let key): model[key] = nil
    case .removeMany(let keys): for key in keys { model[key] = nil }
    case .removeAll: model.removeAll()
    case .trim: break
    }
  }

  var description: String {
    switch self {
    case .set(let key, let value): "set(\(key.prefix(12)), \(value))"
    case .remove(let key): "remove(\(key.prefix(12)))"
    case .removeMany(let keys): "removeMany(\(keys.map { $0.prefix(12) }))"
    case .removeAll(let keepingCapacity): "removeAll(keepingCapacity: \(keepingCapacity))"
    case .trim: "trim"
    }
  }
}

// MARK: - Stores and files

/// A store of each core, with the same configuration, in directories of their own.
private struct StorePair {
  let cxx: TestStore
  let swift: TestStore
  let cxxDirectory: String
  let swiftDirectory: String

  init(configuration: RandomConfiguration) throws {
    self.cxxDirectory = temporaryRootDirectory()
    self.swiftDirectory = temporaryRootDirectory()
    func open(_ core: Core, _ directory: String) throws -> TestStore {
      try makeStore(
        id: "store",
        rootDirectory: directory,
        expectedCapacity: configuration.expectedCapacity,
        compareBeforeSet: configuration.compareBeforeSet,
        itemSizeLimit: configuration.itemSizeLimit,
        core: core
      )
    }
    self.cxx = try open(.cxx, self.cxxDirectory)
    self.swift = try open(.swift, self.swiftDirectory)
  }
}

/// A store of each core over the same files, in multi-process mode.
private func makeSharedStores(
  id: String,
  rootDirectory: String,
  encryption: TestEncryption? = nil
) throws -> (cxx: TestStore, swift: TestStore) {
  func open(_ core: Core) throws -> TestStore {
    try makeStore(
      id: id,
      rootDirectory: rootDirectory,
      isMultiProcess: true,
      encryption: encryption,
      core: core
    )
  }
  return (try open(.cxx), try open(.swift))
}

/// The files under `root`, relative to it, whatever directories they are in.
private func filePaths(under root: String) throws -> [String] {
  try FileManager.default.subpathsOfDirectory(atPath: root)
    .filter { path in
      var isDirectory: ObjCBool = false
      FileManager.default.fileExists(atPath: "\(root)/\(path)", isDirectory: &isDirectory)
      return !isDirectory.boolValue
    }
    .sorted()
}

/// Makes some of the files of a store that no core has open.
private func makeFiles(_ files: DifferentialTests.Files, id: String) throws -> String {
  // A store of the library's, so that the files are where both cores look for them.
  let source = temporaryRootDirectory()
  let store = try makeLibraryStore(id: id, rootDirectory: source)
  store.set(true, forKey: "key")
  store.sync()
  let entry = try #require(try MMKVDirectory(path: source).stores.first)

  let root = temporaryRootDirectory()
  let (from, to) = ("\(source)/\(entry.relativePath)", "\(root)/\(entry.relativePath)")
  try FileManager.default.createDirectory(
    atPath: (to as NSString).deletingLastPathComponent,
    withIntermediateDirectories: true
  )
  if files == .dataOnly || files == .both {
    try FileManager.default.copyItem(atPath: from, toPath: to)
  }
  if files == .metaOnly || files == .both {
    try FileManager.default.copyItem(atPath: from + ".crc", toPath: to + ".crc")
  }
  return root
}
