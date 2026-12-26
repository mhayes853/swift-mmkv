#if os(WASI)
  import Testing
  import WASILibc

  @testable import MHKV

  // Where files cannot be mapped, a change reaches them in calls of its own, and the process can
  // stop between any two. Each test here stops a store before each of its calls in turn, and
  // checks what the files it leaves behind hold.
  @Suite struct WriteBackTests {
    private typealias Contents = [String: [UInt8]]

    /// One change to a store, and what the store holds afterwards.
    private struct Step {
      let change: @Sendable (StoreInstance) -> Void
      let update: @Sendable (inout Contents) -> Void

      static func set(_ key: String, _ value: [UInt8]) -> Step {
        Step(
          change: { store in
            _ = value.withUnsafeBytes { store.set(.bytes($0), forKey: key, expiresInSeconds: 0) }
          },
          update: { $0[key] = value }
        )
      }

      static func remove(_ keys: [String]) -> Step {
        Step(
          change: { _ = $0.removeValues(forKeys: keys) },
          update: { contents in keys.forEach { contents[$0] = nil } }
        )
      }

      static let trim = Step(change: { $0.trim() }, update: { _ in })
      static let clear = Step(change: { $0.clearAll() }, update: { $0 = [:] })
      static let rekey = Step(
        change: { _ = $0.rekey(key: Array("new key".utf8), isAES256: true) },
        update: { _ in }
      )
    }

    private static let key = Array("key".utf8)

    @Test(arguments: [nil, key])
    func `A Store Keeps Every Finished Change Wherever Its Process Stops`(key: [UInt8]?) throws {
      let large = [UInt8](repeating: 7, count: pageSize / 3)
      try self.stopEverywhere(
        in: [
          .set("a", [1]), .set("a", [2]), .set("b", [3, 4]), .set("a", [5, 6, 7]),
          .remove(["b"]), .remove(["missing"]), .set("c", large), .set("d", large),
          .set("c", large.reversed()), .set("d", [8]), .set("c", large), .set("e", large),
          .remove(["a", "c", "d"]), .trim, .set("f", [9]), .clear, .set("g", [10])
        ],
        key: key
      )
    }

    @Test(arguments: [nil, key])
    func `A Store Opens With One Of Its Keys Wherever Its Process Stops Changing Them`(
      key: [UInt8]?
    ) throws {
      try self.stopEverywhere(in: [.set("a", [1]), .set("b", [2]), .rekey], key: key)
    }

    /// Runs `steps` once for each call they make that changes a file, stopping before that call.
    private func stopEverywhere(in steps: [Step], key: [UInt8]?) throws {
      var limit = 0
      var isFinished = false
      while !isFinished {
        let root = temporaryDirectory()
        let process = StoppingProcess(callLimit: limit)
        let store = makeStore(root: root, key: key, fileSystem: process.fileSystem)
        var contents = Contents()
        var allowed = [contents]
        for step in steps where !process.hasStopped {
          step.change(store)
          let before = contents
          step.update(&contents)
          allowed = process.hasStopped ? [before, contents] : [contents]
        }
        isFinished = !process.hasStopped

        // What a new process reads from the files, with the key the store had or its new one.
        let found = [key, Array("new key".utf8)].compactMap { self.contents(in: root, key: $0) }
        #expect(
          found.contains { allowed.contains($0) },
          "Stopped before call \(limit), \(process.refusedCall)."
        )
        limit += 1
      }
      #expect(limit > steps.count)
    }

    /// What the store in `root` holds, or `nil` if `key` is not its key.
    private func contents(in root: String, key: [UInt8]?) -> Contents? {
      let store = makeStore(root: root, key: key, isAES256: key == Array("new key".utf8))
      guard store.loadAndCheckForWrongEncryptionKey() == false else { return nil }
      var contents = Contents()
      for name in store.withState({ $0.allKeys() }) {
        contents[name] = store.withBytes(forKey: name) { $0.withUnsafeBytes(Array.init) }
      }
      return contents
    }
  }

  /// A file system that ends its process's changes to files after `callLimit` of them: every later
  /// call that would change one fails, as if it had never been made.
  private final class StoppingProcess: Sendable {
    private let callLimit: Int
    private let calls = LockedValue([String]())

    init(callLimit: Int) {
      self.callLimit = callLimit
    }

    var hasStopped: Bool { self.calls.get().count > self.callLimit }
    var refusedCall: String { self.calls.get().dropFirst(self.callLimit).first ?? "none" }

    private func allows(_ call: String) -> Bool {
      self.calls.set(self.calls.get() + [call])
      guard self.hasStopped else { return true }
      errno = EIO
      return false
    }

    var fileSystem: FileSystem {
      let live = FileSystem.live
      var fileSystem = live
      fileSystem.write = { descriptor, bytes, count in
        self.allows("write") ? live.write(descriptor, bytes, count) : -1
      }
      fileSystem.ftruncate = { descriptor, size in
        self.allows("ftruncate") ? live.ftruncate(descriptor, size) : -1
      }
      fileSystem.unlink = { path in
        self.allows("unlink") ? live.unlink(path) : -1
      }
      return fileSystem
    }
  }

  private func makeStore(
    root: String,
    key: [UInt8]?,
    isAES256: Bool = false,
    fileSystem: FileSystem = .live
  ) -> StoreInstance {
    StoreInstance(
      StoreConfiguration(
        id: "store",
        rootDirectory: root,
        isMultiProcess: false,
        encryptionKey: key,
        isAES256: isAES256,
        fileSystem: fileSystem
      ),
      root: root
    )
  }
#endif
