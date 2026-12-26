import Foundation
import Testing

@testable import MHKV

@Suite struct OpportunisticCompactionTests {
  // Long intervals let each test advance the deadline explicitly except the worker test.
  private func makeStore(
    policy: MMKVConfiguration.Compaction = .opportunistic(after: .seconds(600)),
    multiProcess: Bool = false,
    encrypted: Bool = false,
    fileSystem: FileSystem = .live
  ) -> StoreInstance {
    let root = temporaryDirectory()
    return StoreInstance(
      StoreConfiguration(
        id: "store",
        rootDirectory: root,
        isMultiProcess: multiProcess,
        compaction: policy,
        encryptionKey: encrypted ? [1, 2, 3] : nil,
        fileSystem: fileSystem
      ),
      root: root
    )
  }

  /// Five records occupy about 5/6 of one page, without forcing a synchronous rewrite.
  private func fill(_ store: StoreInstance, unique: Bool = false) {
    for i in 0..<5 {
      let written = [UInt8](repeating: 65 + UInt8(i), count: pageSize / 6)
        .withUnsafeBytes {
          store.set(.bytes($0), forKey: unique ? "key-\(i)" : "key", expiresInSeconds: 0)
        }
      #expect(written)
    }
  }

  private func makeDue(_ store: StoreInstance) {
    store.state.withLock { $0.pendingCompaction?.earliest = MonotonicInstant(nanoseconds: 0) }
  }

  @Test(.needsFileLocks) func `Only Writable Single Process Stores Opt In`() throws {
    var configuration = MMKVConfiguration.temporary()
    #expect(configuration.compaction == .onDemand)
    #expect(MMKVConfiguration.Compaction.opportunistic == .opportunistic(after: .milliseconds(500)))
    let store = try StoreRegistry.open(configuration)
    configuration.compaction = .opportunistic
    let same = try StoreRegistry.open(configuration)
    #expect(same === store)
    fill(store)
    #expect(store.state.withLock { $0.pendingCompaction == nil })
    _ = store.close()

    configuration.isReadOnly = true
    let reader = try StoreRegistry.open(configuration)
    #expect(reader.compactionIdleNanos == nil)
    _ = reader.close()

    let shared = makeStore(multiProcess: true)
    fill(shared)
    #expect(shared.state.withLock { $0.pendingCompaction == nil })
  }

  @Test(.needsThreads, arguments: [false, true])
  func `The Worker Preserves Capacity And Values Across Reopen`(encrypted: Bool) throws {
    var configuration = MMKVConfiguration.temporary()
    configuration.compaction = .opportunistic(after: .milliseconds(10))
    if encrypted { configuration.encryption = .aes128(key: "abc") }
    let store = try StoreRegistry.open(configuration)
    fill(store)
    let limit = ContinuousClock.now + .seconds(5)
    // Observe the worker without issuing a read that would start the idle interval over.
    while store.state.withLock({ $0.actualSize > pageSize / 2 }) && ContinuousClock.now < limit {
      usleep(5_000)
    }
    #expect(store.dataSize < pageSize / 2)
    #expect(store.totalSize == pageSize)
    #expect(store.set(.int32(42), forKey: "another", expiresInSeconds: 0))
    #expect(store.sync() == true)
    _ = store.close()
    let reopened = try StoreRegistry.open(configuration)
    defer { _ = reopened.close() }
    #expect(reopened.string(forKey: "key") == String(repeating: "E", count: pageSize / 6))
    #expect(reopened.int32(forKey: "another") == 42)
  }

  @Test(.needsThreads) func `Reads And A Busy Store Defer Compaction`() {
    let store = makeStore()
    fill(store)
    makeDue(store)
    let before = store.dataSize
    store.compactIfIdle()
    #expect(store.dataSize == before)
    #expect(store.lockExclusive())
    makeDue(store)
    onAnotherThread { store.compactIfIdle() }
    #expect(store.state.withLock { $0.pendingCompaction != nil })
    #expect(store.unlockExclusive())
    makeDue(store)
    store.compactIfIdle()
    #expect(store.dataSize < before / 2)
    #expect(store.state.withLock { $0.pendingCompaction == nil })
  }

  @Test func `A Nearly Full File With Little To Reclaim Is Left Alone`() {
    let store = makeStore()
    fill(store, unique: true)
    makeDue(store)
    store.compactIfIdle()
    #expect(store.state.withLock { $0.pendingCompaction == nil && $0.journalDescriptor == -1 })
  }

  @Test func `A Write Can Reclaim Space Before The Idle Check`() {
    let store = makeStore()
    let baseline = makeStore(policy: .onDemand)
    let value = String(repeating: "f", count: pageSize / 5)
    for target in [store, baseline] {
      fill(target)
      let pending = target.state.withLock { $0.pendingCompaction != nil }
      #expect(pending == (target === store))
      let written = Array(value.utf8)
        .withUnsafeBytes {
          target.set(.bytes($0), forKey: "key", expiresInSeconds: 0)
        }
      #expect(written)
    }
    // The ordinary growth policy can also make room for future large writes.
    #expect(store.totalSize == baseline.totalSize)
    #expect(store.dataSize == baseline.dataSize)
    #expect(store.dataSize < pageSize / 2)
    #expect(store.state.withLock { $0.pendingCompaction == nil })
    #expect(store.string(forKey: "key") == value)
  }

  @Test func `Release And Close Cancel Pending Work Without Reloading`() {
    let store = makeStore()
    fill(store)
    makeDue(store)
    store.clearMemoryCache()
    store.compactIfIdle()
    #expect(store.state.withLock { $0.pendingCompaction == nil && !$0.file.isFileValid })
    #expect(store.set(.int32(42), forKey: "next", expiresInSeconds: 0))
    #expect(store.state.withLock { $0.pendingCompaction != nil })
    _ = store.close()
    store.compactIfIdle()
    #expect(store.state.withLock { $0.pendingCompaction == nil && !$0.file.isFileValid })
  }

  @Test func `A Failed Idle Rewrite Leaves The Latest Value Readable`() {
    var fs = FileSystem.live
    let calls = LockedValue(0)
    fs.flushToDrive = { fd in
      calls.set(calls.get() + 1)
      if calls.get() == 4 { return -1 }
      return FileSystem.live.flushToDrive(fd)
    }
    let store = makeStore(fileSystem: fs)
    fill(store)
    makeDue(store)
    store.compactIfIdle()
    #expect(calls.get() == 4)
    #expect(store.string(forKey: "key") == String(repeating: "E", count: pageSize / 6))
    #expect(store.state.withLock { $0.pendingCompaction == nil })
  }
}
