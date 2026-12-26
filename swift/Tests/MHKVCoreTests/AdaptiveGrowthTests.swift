import Foundation
import Testing

@testable import MHKV

@Suite struct AdaptiveGrowthTests {
  private func makeStore(_ configure: (inout StoreConfiguration) -> Void = { _ in })
    -> StoreInstance
  {
    let root = temporaryDirectory()
    var configuration = StoreConfiguration(
      id: "store",
      rootDirectory: root,
      isMultiProcess: false,
      growth: .adaptive(upTo: 2 * pageSize)
    )
    configure(&configuration)
    return StoreInstance(configuration, root: root)
  }

  // Fifteen records fit in a page. Write 16 triggers the first rewrite,
  // leaving the previous and current records. Write 30 triggers the second.
  private func overwrite(_ store: StoreInstance, byte: UInt8 = 65, expiry: UInt32 = 0) -> Bool {
    [UInt8](repeating: byte, count: pageSize / 16)
      .withUnsafeBytes {
        store.set(.bytes($0), forKey: "key", expiresInSeconds: expiry)
      }
  }

  private func fill(_ store: StoreInstance, count: Int, expiry: UInt32 = 0) {
    for _ in 0..<count {
      #expect(overwrite(store, expiry: expiry))
    }
  }

  // Control the window without sleeping or relying on the speed of the test machine.
  private func setDeadline(_ store: StoreInstance, to deadline: MonotonicInstant = .distantFuture)
    throws
  {
    try store.state.withLock { state in
      try #require(state.adaptiveGrowthDeadline != nil)
      state.adaptiveGrowthDeadline = deadline
    }
  }

  @Test func `Growth Uses Whole Pages And Fits Record Offsets`() {
    typealias Growth = MMKVConfiguration.Growth
    #expect(Growth.adaptive(upTo: -1) == .default)
    #expect(Growth.adaptive(upTo: pageSize - 1) == .default)
    #expect(Growth.adaptive(upTo: 3 * pageSize - 1) == .adaptive(upTo: 2 * pageSize))
    let largest = Growth.adaptive(upTo: .max).adaptiveLimit
    #expect(largest > 0 && largest % pageSize == 0)
    #expect(UInt32(exactly: largest) != nil)
    #if _pointerBitWidth(_64)
      #expect(largest == Int(UInt32.max) + 1 - pageSize)
    #endif
  }

  @Test func `The First Open Selects Growth Independently Of Compaction`() throws {
    var configuration = MMKVConfiguration.temporary()
    #expect(configuration.growth == .default)
    let first = try StoreRegistry.open(configuration)
    configuration.growth = .adaptive(upTo: 3 * pageSize - 1)
    configuration.compaction = .opportunistic
    let second = try StoreRegistry.open(configuration)
    #expect(first === second)
    #expect(first.state.withLock { $0.adaptiveGrowthLimit == 0 })
    _ = first.close()

    let reopened = try StoreRegistry.open(configuration)
    #expect(reopened.totalSize == pageSize)
    #expect(reopened.state.withLock { $0.adaptiveGrowthLimit == 2 * pageSize })
    #expect(reopened.compactionIdleNanos != nil)
    _ = reopened.close()

    configuration.isReadOnly = true
    let reader = try StoreRegistry.open(configuration)
    defer { _ = reader.close() }
    #expect(reader.state.withLock { $0.adaptiveGrowthLimit == 0 })
  }

  @Test func `Each Pair Of Rewrites Grows At Most Twofold And Respects Whole Pages`() throws {
    var configuration = MMKVConfiguration.temporary()
    configuration.growth = .adaptive(upTo: 4 * pageSize - 1)
    let store = try StoreRegistry.open(configuration)
    fill(store, count: 16)
    #expect(store.totalSize == pageSize)
    try setDeadline(store)
    fill(store, count: 14)
    #expect(store.totalSize == 2 * pageSize)
    #expect(store.state.withLock { $0.adaptiveGrowthDeadline == nil })
    // With two pages the record headers can displace one record on smaller pages.
    fill(store, count: 30)
    #expect(store.totalSize == 2 * pageSize)
    try setDeadline(store)
    fill(store, count: 130)
    #expect(store.totalSize == 3 * pageSize)
    #expect(overwrite(store, byte: 66))
    #expect(store.sync() == true)
    _ = store.close()

    configuration.growth = .default
    let reopened = try StoreRegistry.open(configuration)
    defer { _ = reopened.close() }
    let expected = String(repeating: "B", count: pageSize / 16)
    #expect(reopened.string(forKey: "key") == expected)
    #expect(reopened.totalSize == 3 * pageSize)
    reopened.trim()
    #expect(reopened.totalSize == pageSize)
    #expect(reopened.string(forKey: "key") == expected)
  }

  @Test func `An Expired Window Starts A New Pair`() throws {
    let store = makeStore()
    defer { _ = store.close() }
    fill(store, count: 16)
    try setDeadline(store, to: MonotonicInstant(nanoseconds: 0))
    fill(store, count: 14)
    #expect(store.totalSize == pageSize)
    try setDeadline(store)
    store.clearMemoryCache()
    #expect(store.state.withLock { $0.adaptiveGrowthDeadline == nil })
  }

  @Test func `Idle Compaction Breaks The Pair Without Growing`() throws {
    let store = makeStore { $0.compaction = .opportunistic(after: .seconds(600)) }
    defer { _ = store.close() }
    fill(store, count: 28)
    try setDeadline(store)
    store.state.withLock { $0.pendingCompaction?.earliest = MonotonicInstant(nanoseconds: 0) }
    store.compactIfIdle()
    #expect(store.state.withLock { $0.adaptiveGrowthDeadline == nil })
    #expect(store.totalSize == pageSize)
  }

  enum IneligibleStore: CaseIterable {
    case disabled, shared, encrypted, expiring
  }

  @Test(arguments: IneligibleStore.allCases)
  func `Stores Without Adaptive Growth Keep Their Original Size`(mode: IneligibleStore) {
    let store = makeStore {
      switch mode {
      case .disabled: $0.growth = .default
      case .shared: $0.isMultiProcess = true
      case .encrypted: $0.encryptionKey = [1, 2, 3]
      case .expiring: break  // Set an expiry on each write below.
      }
    }
    defer { _ = store.close() }
    fill(store, count: 30, expiry: mode == .expiring ? 3600 : 0)
    #expect(store.totalSize == pageSize)
    #expect(store.state.withLock { $0.adaptiveGrowthDeadline == nil })
  }

  @Test func `Initial Capacity And Ordinary Growth May Exceed The Ceiling`() throws {
    var configuration = MMKVConfiguration.temporary()
    configuration.expectedCapacity = 3 * pageSize
    configuration.growth = .adaptive(upTo: 2 * pageSize)
    let store = try StoreRegistry.open(configuration)
    defer { _ = store.close() }
    #expect(store.totalSize == 3 * pageSize)
    let bytes = [UInt8](repeating: 65, count: 4 * pageSize)
    let written = bytes.withUnsafeBytes {
      store.set(.bytes($0), forKey: "big", expiresInSeconds: 0)
    }
    #expect(written)
    #expect(store.totalSize > bytes.count)
    store.clearMemoryCache()
    #expect(store.string(forKey: "big")?.utf8.count == bytes.count)
  }

  private func prepareResize(fileSystem: FileSystem) throws -> StoreInstance {
    let store = makeStore { $0.fileSystem = fileSystem }
    fill(store, count: 29)
    try setDeadline(store)
    return store
  }

  @Test func `A Refused Extension Falls Back To Ordinary Compaction`() throws {
    var fileSystem = FileSystem.live
    let refused = LockedValue(false)
    fileSystem.ftruncate = { descriptor, size in
      if size == 2 * pageSize {
        refused.set(true)
        errno = ENOSPC
        return -1
      }
      return FileSystem.live.ftruncate(descriptor, size)
    }
    let store = try prepareResize(fileSystem: fileSystem)
    defer { _ = store.close() }
    #expect(overwrite(store, byte: 66))
    #expect(refused.get())
    #expect(store.totalSize == pageSize)
    #expect(store.sync() == true)
    store.clearMemoryCache()
    #expect(store.string(forKey: "key") == String(repeating: "B", count: pageSize / 16))
  }

  @Test func `A Failed Remap Preserves The Last Value And Allows Retry`() throws {
    var fileSystem = FileSystem.live
    let failed = LockedValue(false)
    fileSystem.mmap = { hint, size, protection, descriptor in
      if size == 2 * pageSize && !failed.get() {
        failed.set(true)
        errno = ENOMEM
        return nil
      }
      return FileSystem.live.mmap(hint, size, protection, descriptor)
    }
    let store = try prepareResize(fileSystem: fileSystem)
    defer { _ = store.close() }
    #expect(!overwrite(store, byte: 66))
    #expect(failed.get())
    #expect(store.string(forKey: "key") == String(repeating: "A", count: pageSize / 16))
    #expect(overwrite(store, byte: 66))
    #expect(store.sync() == true)
    store.clearMemoryCache()
    #expect(store.string(forKey: "key") == String(repeating: "B", count: pageSize / 16))
  }
}
