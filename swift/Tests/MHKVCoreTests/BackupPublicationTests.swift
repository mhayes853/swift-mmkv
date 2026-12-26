import Foundation
import Testing

@testable import MHKV

@Suite struct BackupPublicationTests {
  @Test(arguments: 1...(flushesDirectories ? 4 : 2))
  func `A First Backup Is Either Absent Or Complete And Can Be Retried`(failure: Int) throws {
    let paths = StorePaths(id: "store", root: temporaryDirectory())
    let backup = MMKVDirectory(path: paths.root)
    let snapshot = try self.snapshot(value: 1)
    #expect(!snapshot.publish(to: paths, fileSystem: self.failingFlush(failure)))
    // The last directory sync can fail after publication.
    #expect(backup.containsStore(id: "store") == (failure == 4))
    #expect(try backup.stores.count == (failure == 4 ? 1 : 0))
    if failure == 4 { #expect(backup.isStoreValid(id: "store")) }
    #expect(snapshot.publish(to: paths))
    #expect(backup.isStoreValid(id: "store"))
    #expect(self.read(paths) == 1)
  }

  @Test(arguments: 1...(flushesDirectories ? 6 : 5))
  func `An Interrupted Replacement Keeps The Previous Backup`(failure: Int) throws {
    let paths = StorePaths(id: "store", root: temporaryDirectory())
    let backup = MMKVDirectory(path: paths.root)
    let old = try self.snapshot(value: 1)
    let new = try self.snapshot(value: 2)
    try #require(old.publish(to: paths))
    let identity = FileIdentity(path: paths.meta)

    #expect(!new.publish(to: paths, fileSystem: self.failingFlush(failure)))
    #expect(backup.isStoreValid(id: "store"))
    #expect(self.read(paths) == 1)
    #expect(new.publish(to: paths))
    #expect(FileIdentity(path: paths.meta) == identity)
    #expect(self.read(paths) == 2)
  }

  @Test(arguments: [true, false])
  func `Restore Recovers A Torn Backup Before Checking It`(bulk: Bool) throws {
    let id: MMKVStore.ID = "user/42"
    let backup = MMKVDirectory(path: temporaryDirectory())
    let paths = StorePaths(id: id.rawValue, root: backup.path)
    try #require(makeDirectories(paths.directory))
    let old = try self.snapshot(value: 1)
    let new = try self.snapshot(value: 2)
    try #require(old.publish(to: paths))
    // The flush of the data, after those of the journal, its directory, and the metadata.
    let dataFlush = flushesDirectories ? 4 : 3
    try #require(!new.publish(to: paths, fileSystem: self.failingFlush(dataFlush)))
    // Deliberately bypass writable recovery to confirm the data and metadata disagree.
    #expect(StoreSnapshot(paths: paths) == nil)
    let destination = MMKVDirectory(path: temporaryDirectory())
    if bulk {
      #expect(try destination.restoreAllStores(from: backup) == 1)
    } else {
      #expect(try destination.restoreStore(id: id, from: backup))
    }
    #expect(StoreSnapshot(paths: paths) != nil)
    #expect(self.read(StorePaths(id: id.rawValue, root: destination.path)) == 1)
  }

  @Test func `An Invalid Source Cannot Replace A Good Backup`() throws {
    let source = MMKVDirectory(path: temporaryDirectory())
    let backup = MMKVDirectory(path: temporaryDirectory())
    let snapshot = try self.snapshot(value: 1)
    let paths = StorePaths(id: "store", root: source.path)
    try #require(snapshot.publish(to: paths))
    try #require(try source.backUpStore(id: "store", to: backup))
    try writeFile([0, 0, 0, 0], atPath: paths.data)
    #expect(throws: MMKVError.self) { try source.backUpStore(id: "store", to: backup) }
    #expect(self.read(StorePaths(id: "store", root: backup.path)) == 1)
  }

  private func snapshot(value: Int32) throws -> StoreSnapshot {
    let root = temporaryDirectory()
    let store = StoreInstance(
      StoreConfiguration(id: "store", rootDirectory: root, isMultiProcess: false),
      root: root
    )
    try #require(store.set(.int32(value), forKey: "value", expiresInSeconds: 0))
    return try #require(StoreSnapshot(paths: store.paths))
  }

  private func read(_ paths: StorePaths) -> Int32? {
    let config = StoreConfiguration(id: "store", rootDirectory: paths.root, isMultiProcess: false)
    return StoreInstance(config, paths: paths).int32(forKey: "value")
  }

  private func failingFlush(_ failure: Int) -> FileSystem {
    let calls = LockedValue(0)
    var fs = FileSystem.live
    fs.flushToDrive = { fd in
      calls.set(calls.get() + 1)
      if calls.get() == failure {
        errno = EIO
        return -1
      }
      return FileSystem.live.flushToDrive(fd)
    }
    return fs
  }
}
