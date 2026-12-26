import Foundation
import Testing

@testable import MHKV

// The operations on a store's files that do not open it. `Reference/Tests` compares them with the
// C++ core's on the same files.
@Suite(.serialized) struct StoreStorageTests {
  private enum Files: CaseIterable {
    case none, dataOnly, metaOnly, both
  }

  @Test(arguments: Files.allCases, ["plain", "with/slash"])
  private func `A Store Exists When Both Of Its Files Do`(files: Files, id: String) throws {
    let root = try makeFiles(files, id: id)
    #expect(StoreStorage.exists(id: id, rootDirectory: root) == (files == .both))
  }

  @Test(arguments: Files.allCases, ["plain", "with/slash"])
  private func `Removal Deletes Whichever Files There Are`(files: Files, id: String) throws {
    let root = try makeFiles(files, id: id)
    #expect(StoreStorage.remove(id: id, rootDirectory: root) == (files != .none))
    let dataPath = StorePaths(id: id, root: StorePaths.normalizedRoot(root)).data
    #expect(!FileManager.default.fileExists(atPath: dataPath))
    #expect(!FileManager.default.fileExists(atPath: dataPath + ".crc"))
  }

  #if !os(WASI)
    // Synchronous, with the removal on a thread of its own: removing holds the registry's lock
    // while it waits for the file lock, as the C++ core does, which would starve Swift
    // concurrency's threads.
    @Test func `Removal Waits For Another Holder Of The File Lock`() throws {
      let root = try makeFiles(.both, id: "locked")
      let metaPath = StorePaths(id: "locked", root: StorePaths.normalizedRoot(root)).meta
      let descriptor = open(metaPath, O_RDONLY)
      defer { close(descriptor) }
      let otherLock = FileLock(descriptor: descriptor)
      otherLock.lock(.shared)
      let done = DispatchSemaphore(value: 0)
      let removed = LockedValue(false)
      Thread {
        removed.set(StoreStorage.remove(id: "locked", rootDirectory: root))
        done.signal()
      }
      .start()
      #expect(done.wait(timeout: .now() + .milliseconds(300)) == .timedOut)
      #expect(FileManager.default.fileExists(atPath: metaPath))
      otherLock.unlock(.shared)
      done.wait()
      #expect(removed.get())
      #expect(!FileManager.default.fileExists(atPath: metaPath))
    }
  #endif

  private func makeFiles(_ files: Files, id: String) throws -> String {
    let root = temporaryDirectory()
    let dataPath = StorePaths(id: id, root: root).data
    try FileManager.default.createDirectory(
      atPath: (dataPath as NSString).deletingLastPathComponent,
      withIntermediateDirectories: true
    )
    if files == .dataOnly || files == .both {
      try Data(repeating: 0, count: 4_096).write(to: URL(fileURLWithPath: dataPath))
    }
    if files == .metaOnly || files == .both {
      try Data(repeating: 0, count: 4_096).write(to: URL(fileURLWithPath: dataPath + ".crc"))
    }
    return root
  }
}
