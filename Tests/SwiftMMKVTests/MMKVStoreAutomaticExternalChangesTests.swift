import Foundation
@_spi(Engines) @testable import SwiftMMKV
import Testing

#if canImport(Darwin)
  import Darwin
  import Dispatch
  import notify
#elseif canImport(Android)
  import Android
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif

/// Automatic external-change detection (polling and cross-process notifications) on the Swift
/// engine.
@Suite(.requires(.store, .multiProcess, .externalKeys))
struct MMKVStoreAutomaticExternalChangesTests {
  /// Waits up to `timeout` until `condition` returns `true`.
  private func waitUntil(
    timeout: Duration = .seconds(3),
    _ condition: @escaping @Sendable () -> Bool
  ) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
      if ContinuousClock.now >= deadline {
        return false
      }
      try? await Task.sleep(for: .milliseconds(5))
    }
    return true
  }

  // MARK: - Configuration

  @Test func `ExternalChanges Values Compare And Hash As Expected`() {
    #expect(MMKVConfiguration.ExternalChanges.default == .polling(every: .milliseconds(250)))
    #expect(MMKVConfiguration.ExternalChanges.default != .notificationsOnly)
    #expect(MMKVConfiguration.ExternalChanges.default != .manual)
    #expect(
      MMKVConfiguration.ExternalChanges.polling(every: .milliseconds(10), notifications: true)
        != .polling(every: .milliseconds(10), notifications: false)
    )
    // Intervals shorter than 1 ms clamp to 1 ms.
    #expect(
      MMKVConfiguration.ExternalChanges.polling(every: .zero)
        == .polling(every: .milliseconds(1))
    )
    #expect(
      MMKVConfiguration.ExternalChanges.polling(every: .seconds(-5))
        == .polling(every: .milliseconds(1))
    )
  }

  // MARK: - Polling

  @Test(arguments: [nil, MMKVConfiguration.Encryption.aes128(key: "secret")])
  func `Default Configuration Automatically Detects External Appends And Rewrites`(
    encryption: MMKVConfiguration.Encryption?
  ) async throws {
    let (other, store) = try makeLinkedStores(
      mode: .multiProcess,
      encryption: encryption,
      externalChanges: .default
    )
    other.set("keep", forKey: "kept")
    other.set("drop", forKey: "removed")
    let recorder = ChangeRecorder()
    let subscription = store.subscribe(recorder.record)
    defer { subscription.cancel() }

    other.set("hello", forKey: "greeting")
    #expect(await self.waitUntil { recorder.all.contains(.externalKey("greeting")) })
    #expect(store.value(forKey: "greeting", as: String.self) == "hello")

    // Removing multiple keys triggers a full rewrite of the file.
    other.removeValues(forKeys: ["removed", "absent"])
    #expect(await self.waitUntil { recorder.all.contains(.externalKey("removed")) })
    #expect(store.value(forKey: "removed", as: String.self) == nil)
    #expect(store.value(forKey: "kept", as: String.self) == "keep")
  }

  @Test func `Custom Polling Interval Delivers Changes To Async Sequences`() async throws {
    let (other, store) = try makeLinkedStores(
      mode: .multiProcess,
      externalChanges: .polling(every: .milliseconds(10), notifications: false)
    )
    var values = store.values(forKey: "volume", as: Double.self).makeAsyncIterator()
    #expect(await values.next() == .some(nil))

    other.set(0.75, forKey: "volume")
    #expect(await values.next() == .some(0.75))

    other.removeValue(forKey: "volume")
    #expect(await values.next() == .some(nil))
  }

  @Test func `Detects Writes Made By The C++ Engine Automatically`() async throws {
    let directory = temporaryRootDirectory()
    let cxx = try makeStore(
      id: "interop-auto",
      rootDirectory: directory,
      mode: .multiProcess,
      engine: .cxx
    )
    let swift = try makeStore(
      id: "interop-auto",
      rootDirectory: directory,
      mode: .multiProcess,
      externalChanges: .polling(every: .milliseconds(10), notifications: false),
      engine: .swift
    )
    let recorder = ChangeRecorder()
    let subscription = swift.subscribe(recorder.record)
    defer { subscription.cancel() }

    cxx.set("from-react-native", forKey: "token")
    #expect(await self.waitUntil { recorder.all == [.externalKey("token")] })
    #expect(swift.value(forKey: "token", as: String.self) == "from-react-native")
  }

  @Test func `Manual Configuration Does Not Check Until Asked`() async throws {
    let (other, store) = try makeLinkedStores(mode: .multiProcess, externalChanges: .manual)
    let recorder = ChangeRecorder()
    let subscription = store.subscribe(recorder.record)
    defer { subscription.cancel() }

    other.set("value", forKey: "key")
    try await Task.sleep(for: .milliseconds(60))
    #expect(recorder.all.isEmpty)

    store.checkForExternalChanges()
    #expect(recorder.batches == [[.externalKey("key")]])
  }

  @Test func `NotificationsOnly Does Not Poll`() async throws {
    // Open the writer as `.manual` so it posts no cross-process notifications, verifying that a
    // `.notificationsOnly` reader runs no polling timer on any platform.
    let (other, store) = try makeLinkedStores(
      mode: .multiProcess,
      externalChanges: .manual,
      secondExternalChanges: .notificationsOnly
    )
    let recorder = ChangeRecorder()
    let subscription = store.subscribe(recorder.record)
    defer { subscription.cancel() }

    other.set("value", forKey: "key")
    try await Task.sleep(for: .milliseconds(60))
    #expect(recorder.all.isEmpty)

    store.checkForExternalChanges()
    #expect(recorder.batches == [[.externalKey("key")]])
  }

  // MARK: - Lifecycle

  @Test func `Stops Polling When The Last Subscription Ends And Resumes For A New One`()
    async throws
  {
    let (other, store) = try makeLinkedStores(
      mode: .multiProcess,
      externalChanges: .polling(every: .milliseconds(10), notifications: false)
    )
    let firstRecorder = ChangeRecorder()
    let firstSubscription = store.subscribe(firstRecorder.record)

    other.set("one", forKey: "a")
    #expect(await self.waitUntil { firstRecorder.all == [.externalKey("a")] })
    firstSubscription.cancel()

    other.set("two", forKey: "b")
    try await Task.sleep(for: .milliseconds(50))
    #expect(firstRecorder.all == [.externalKey("a")])

    // Subscribing again reloads any earlier writes during setup, then polls for subsequent ones.
    let secondRecorder = ChangeRecorder()
    let secondSubscription = store.subscribe(secondRecorder.record)
    defer { secondSubscription.cancel() }

    other.set("three", forKey: "c")
    #expect(await self.waitUntil { secondRecorder.all.contains(.externalKey("c")) })
    #expect(store.value(forKey: "c", as: String.self) == "three")
  }

  @Test func `Pauses While Suspended And Avoids Duplicate Batch On Resume`() async throws {
    let (other, store) = try makeLinkedStores(
      mode: .multiProcess,
      externalChanges: .polling(every: .milliseconds(10), notifications: false)
    )
    let recorder = ChangeRecorder()
    let subscription = store.subscribe(recorder.record)
    defer { subscription.cancel() }

    store.suspend()
    other.set("while-suspended", forKey: "a")
    try await Task.sleep(for: .milliseconds(60))
    #expect(recorder.all.isEmpty)

    store.resume()
    // Wait several poll cycles: `.resumed` already notified listeners, so no redundant external
    // batch should arrive for the write made during suspension.
    try await Task.sleep(for: .milliseconds(60))
    #expect(recorder.batches == [[.wholeStore(.resumed)]])
    #expect(store.value(forKey: "a", as: String.self) == "while-suspended")

    // Writes after resume are still picked up automatically.
    other.set("after-resume", forKey: "b")
    #expect(await self.waitUntil { recorder.all.contains(.externalKey("b")) })
    #expect(store.value(forKey: "b", as: String.self) == "after-resume")
  }

  @Test func `A Store Subscribed While Suspended Polls Automatically Once Resumed`() async throws {
    let (other, store) = try makeLinkedStores(
      mode: .multiProcess,
      externalChanges: .polling(every: .milliseconds(10), notifications: false)
    )
    store.suspend()
    let recorder = ChangeRecorder()
    let subscription = store.subscribe(recorder.record)
    defer { subscription.cancel() }

    store.resume()
    #expect(recorder.batches == [[.wholeStore(.resumed)]])

    // No manual read before the external write: resume loaded the store and started polling.
    other.set("live", forKey: "k")
    #expect(await self.waitUntil { recorder.all.contains(.externalKey("k")) })
    #expect(store.value(forKey: "k", as: String.self) == "live")
  }

  @Test func `Closing A Store From Inside A Polled Listener Does Not Deadlock`() async throws {
    let (other, store) = try makeLinkedStores(
      mode: .multiProcess,
      externalChanges: .polling(every: .milliseconds(10), notifications: false)
    )
    let recorder = ChangeRecorder()
    let subscription = store.subscribe { batch in
      recorder.record(batch)
      if batch.hasChangeCandidate(forKey: "close-me") {
        store.close()
      }
    }
    defer { subscription.cancel() }

    other.set(true, forKey: "close-me")
    #expect(await self.waitUntil { recorder.all.contains(.wholeStore(.closed)) })
    #expect(store.isClosed)
    #expect(recorder.batches == [[.externalKey("close-me")], [.wholeStore(.closed)]])
  }

  @Test func `Multiple Polled Stores Share The Poller Independently`() async throws {
    let (other1, store1) = try makeLinkedStores(
      mode: .multiProcess,
      externalChanges: .polling(every: .milliseconds(10), notifications: false)
    )
    let (other2, store2) = try makeLinkedStores(
      mode: .multiProcess,
      externalChanges: .polling(every: .milliseconds(15), notifications: false)
    )
    let recorder1 = ChangeRecorder()
    let recorder2 = ChangeRecorder()
    let sub1 = store1.subscribe(recorder1.record)
    let sub2 = store2.subscribe(recorder2.record)
    defer {
      sub1.cancel()
      sub2.cancel()
    }

    other1.set(1, forKey: "first")
    other2.set(2, forKey: "second")

    #expect(
      await self.waitUntil {
        recorder1.all == [.externalKey("first")] && recorder2.all == [.externalKey("second")]
      }
    )
  }

  // MARK: - Darwin Push Notifications

  #if canImport(Darwin)
    @Test func `NotificationsOnly Wakes Immediately On Darwin Notification`() async throws {
      let (other, store) = try makeLinkedStores(
        mode: .multiProcess,
        externalChanges: .notificationsOnly
      )
      let name = CrossProcessNotifier.notificationName(for: store.configuration)
      let recorder = ChangeRecorder()
      let subscription = store.subscribe(recorder.record)
      defer { subscription.cancel() }

      other.set("pushed", forKey: "key")
      try await Task.sleep(for: .milliseconds(40))
      #expect(recorder.all.isEmpty)

      _ = notify_post(name)
      #expect(await self.waitUntil { recorder.batches == [[.externalKey("key")]] })
      #expect(store.value(forKey: "key", as: String.self) == "pushed")
    }

    @Test func `MultiProcess Writer Posts Darwin Notification Even Without Local Listeners`()
      async throws
    {
      let writer = try makeStore(
        id: "writer-push-\(UUID().uuidString)",
        mode: .multiProcess,
        externalChanges: .notificationsOnly
      )
      let name = CrossProcessNotifier.notificationName(for: writer.configuration)
      let counter = DarwinNotificationCounter(name: name)
      defer { counter.cancel() }

      // Isolated write posts immediately.
      #expect(writer.set("hello", forKey: "greeting"))
      #expect(await self.waitUntil { counter.count >= 1 })

      // A locked batch posts after releasing the lock.
      let beforeBatch = counter.count
      try await Task.sleep(for: .milliseconds(5))
      writer.withExclusiveLock { store in
        store.set("a", forKey: "k1")
        store.set("b", forKey: "k2")
      }
      #expect(await self.waitUntil { counter.count > beforeBatch })

      // `removeAll` without local listeners also posts.
      let beforeClear = counter.count
      try await Task.sleep(for: .milliseconds(5))
      writer.removeAll()
      #expect(await self.waitUntil { counter.count > beforeClear })
    }
  #endif

  // MARK: - Linux And Android Push Notifications

  #if os(Linux) || os(Android)
    @Test func `NotificationsOnly Wakes Immediately On External Writes`() async throws {
      let (writer, reader) = try makeLinkedStores(
        mode: .multiProcess,
        externalChanges: .notificationsOnly
      )
      let recorder = ChangeRecorder()
      let subscription = reader.subscribe(recorder.record)
      defer { subscription.cancel() }

      // Isolated write from a writer with no local listeners wakes the reader via inotify.
      #expect(writer.set("pushed", forKey: "greeting"))
      #expect(await self.waitUntil { recorder.all == [.externalKey("greeting")] })
      #expect(reader.value(forKey: "greeting", as: String.self) == "pushed")

      // A locked batch wakes the reader after releasing the lock.
      writer.withExclusiveLock { store in
        store.set("a", forKey: "k1")
        store.set("b", forKey: "k2")
      }
      #expect(
        await self.waitUntil {
          recorder.all.contains(.externalKey("k1")) && recorder.all.contains(.externalKey("k2"))
        }
      )
      #expect(reader.value(forKey: "k1", as: String.self) == "a")
      #expect(reader.value(forKey: "k2", as: String.self) == "b")

      // `removeAll` without local listeners also wakes the reader.
      let batchesBeforeClear = recorder.batches.count
      writer.removeAll()
      #expect(await self.waitUntil { recorder.batches.count > batchesBeforeClear })
      #expect(reader.keys.isEmpty)
    }

    @Test func `NotificationsOnly Wakes Immediately On Direct Metadata Touch`() async throws {
      let (other, store) = try makeLinkedStores(
        mode: .multiProcess,
        externalChanges: .manual,
        secondExternalChanges: .notificationsOnly
      )
      let recorder = ChangeRecorder()
      let subscription = store.subscribe(recorder.record)
      defer { subscription.cancel() }

      other.set("touched", forKey: "key")
      try await Task.sleep(for: .milliseconds(40))
      #expect(recorder.all.isEmpty)

      let metaPath = CrossProcessNotifier.metaFilePath(for: store.configuration)
      #expect(utimensat(Int32(AT_FDCWD), metaPath, nil, 0) == 0)
      #expect(await self.waitUntil { recorder.batches == [[.externalKey("key")]] })
      #expect(store.value(forKey: "key", as: String.self) == "touched")
    }

    @Test func `Cancelling One Subscription On Shared Inode Keeps Other Watch Active`()
      async throws
    {
      let (writer, reader) = try makeLinkedStores(
        mode: .multiProcess,
        externalChanges: .notificationsOnly
      )
      let writerSubscription = writer.subscribe { _ in }
      let recorder = ChangeRecorder()
      let readerSubscription = reader.subscribe(recorder.record)
      defer { readerSubscription.cancel() }

      // Both stores share the same `.crc` inode (and therefore the same inotify watch
      // descriptor). Cancelling one must not remove the watch for the other.
      writerSubscription.cancel()

      writer.set("still-watching", forKey: "alive")
      #expect(await self.waitUntil { recorder.batches == [[.externalKey("alive")]] })
      #expect(reader.value(forKey: "alive", as: String.self) == "still-watching")
    }

    @Test func `Closing A Store From Inside An Inotify Listener Does Not Deadlock`() async throws {
      let (writer, reader) = try makeLinkedStores(
        mode: .multiProcess,
        externalChanges: .notificationsOnly
      )
      let recorder = ChangeRecorder()
      let subscription = reader.subscribe { batch in
        recorder.record(batch)
        if batch.hasChangeCandidate(forKey: "close-me") {
          reader.close()
        }
      }
      defer { subscription.cancel() }

      writer.set(true, forKey: "close-me")
      #expect(await self.waitUntil { recorder.all.contains(.wholeStore(.closed)) })
      #expect(reader.isClosed)
      #expect(recorder.batches == [[.externalKey("close-me")], [.wholeStore(.closed)]])
    }
  #endif

  // MARK: - Multi-Process End-To-End

  #if os(macOS) || os(Linux)
    @Test func `Receives And Handles 100 Push Notifications From An External Process`()
      async throws
    {
      let notificationCount = 100
      let directory = temporaryRootDirectory()
      let id = MMKVStore.ID(rawValue: "external-process-\(UUID().uuidString)")
      let readyPath = "\(directory)/helper.ready"
      let store = try makeStore(
        id: id,
        rootDirectory: directory,
        mode: .multiProcess,
        externalChanges: .notificationsOnly,
        engine: .swift
      )

      let received = ValueRecorder<(changes: [Change], values: [Int?])>()
      let subscription = store.subscribe { batch in
        let values = batch.keys.map { batch.value(forKey: $0, as: Int.self) }
        received.record((batch.changes, values))
      }
      defer { subscription.cancel() }

      let stdinPipe = Pipe()
      let stderrPipe = Pipe()
      let process = Process()
      process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
      process.arguments = Self.childProcessArguments(filter: "externalProcessNotificationWriter")
      var environment = ProcessInfo.processInfo.environment
      environment["SWIFTMMKV_TEST_ENGINE"] = "swift"
      environment["SWIFTMMKV_EXTERNAL_WRITER_DIR"] = directory
      environment["SWIFTMMKV_EXTERNAL_WRITER_ID"] = id.rawValue
      environment["SWIFTMMKV_EXTERNAL_WRITER_COUNT"] = "\(notificationCount)"
      environment["SWIFTMMKV_EXTERNAL_WRITER_READY"] = readyPath
      process.environment = environment
      process.standardInput = stdinPipe
      process.standardOutput = FileHandle.nullDevice
      process.standardError = stderrPipe
      try process.run()
      defer {
        if process.isRunning {
          process.terminate()
        }
      }

      // Wait until the child process has opened the shared store.
      let ready = await self.waitUntil(timeout: .seconds(10)) {
        FileManager.default.fileExists(atPath: readyPath) || !process.isRunning
      }
      if !ready || !FileManager.default.fileExists(atPath: readyPath) {
        let stderr = String(
          decoding: stderrPipe.fileHandleForReading.readDataToEndOfFile(),
          as: UTF8.self
        )
        Issue.record("External helper process did not become ready. stderr: \(stderr)")
        return
      }

      let writeFD = stdinPipe.fileHandleForWriting.fileDescriptor
      for index in 0..<notificationCount {
        var signalByte = UInt8(ascii: "N")
        var sent = false
        while true {
          let written = write(writeFD, &signalByte, 1)
          if written == 1 {
            sent = true
            break
          }
          if written < 0 && errno == EINTR { continue }
          break
        }
        try #require(sent)

        let delivered = await self.waitUntil(timeout: .seconds(5)) {
          received.all.count > index
        }
        try #require(delivered, "Timed out waiting for external notification \(index)")
        let entry = received.all[index]
        #expect(entry.changes == [.externalKey("notification.\(index)")])
        #expect(entry.values == [index])
      }

      try stdinPipe.fileHandleForWriting.close()
      process.waitUntilExit()
      #expect(process.terminationStatus == 0)
      #expect(received.all.count == notificationCount)
      #expect(store.count == notificationCount)
      for index in 0..<notificationCount {
        #expect(store.value(forKey: "notification.\(index)", as: Int.self) == index)
      }
    }

    @Test(
      .enabled(if: ProcessInfo.processInfo.environment["SWIFTMMKV_EXTERNAL_WRITER_DIR"] != nil)
    )
    func externalProcessNotificationWriter() throws {
      let env = ProcessInfo.processInfo.environment
      let directory = try #require(env["SWIFTMMKV_EXTERNAL_WRITER_DIR"])
      let id = try #require(env["SWIFTMMKV_EXTERNAL_WRITER_ID"])
      let count = try #require(env["SWIFTMMKV_EXTERNAL_WRITER_COUNT"].flatMap(Int.init))
      let readyPath = try #require(env["SWIFTMMKV_EXTERNAL_WRITER_READY"])

      let store = try makeStore(
        id: MMKVStore.ID(rawValue: id),
        rootDirectory: directory,
        mode: .multiProcess,
        externalChanges: .notificationsOnly,
        engine: .swift
      )
      _ = store.count
      #expect(FileManager.default.createFile(atPath: readyPath, contents: Data()))

      func readByte() -> UInt8? {
        var value: UInt8 = 0
        while true {
          let countRead = read(STDIN_FILENO, &value, 1)
          if countRead == 1 { return value }
          if countRead < 0 && errno == EINTR { continue }
          return nil
        }
      }

      for index in 0..<count {
        try #require(readByte() != nil)
        #expect(store.set(index, forKey: "notification.\(index)"))
      }

      // Wait for the parent to close stdin after verifying the final notification.
      _ = readByte()
      store.close()
    }

    private static func childProcessArguments(filter: String) -> [String] {
      let raw = CommandLine.arguments
      var arguments = [String]()
      for flag in ["--test-bundle-path", "--testing-library"] {
        if let index = raw.firstIndex(of: flag), index + 1 < raw.count {
          arguments.append(contentsOf: [flag, raw[index + 1]])
        }
      }
      #if os(Linux)
        if !arguments.contains("--testing-library") {
          arguments.append(contentsOf: ["--testing-library", "swift-testing"])
        }
      #endif
      arguments.append(contentsOf: ["--filter", filter])
      return arguments
    }
  #endif
}

#if canImport(Darwin)
  /// Counts Darwin notifications delivered for one notification name.
  private final class DarwinNotificationCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _count = 0
    private var token: Int32 = NOTIFY_TOKEN_INVALID

    var count: Int {
      self.lock.withLock { self._count }
    }

    init(name: String) {
      let queue = DispatchQueue(label: "swiftmmkv.tests.darwin-counter")
      var token: Int32 = NOTIFY_TOKEN_INVALID
      let status = notify_register_dispatch(name, &token, queue) { [weak self] _ in
        self?.increment()
      }
      if status == NOTIFY_STATUS_OK {
        self.token = token
      }
    }

    deinit {
      self.cancel()
    }

    func cancel() {
      let token = self.lock.withLock { () -> Int32 in
        defer { self.token = NOTIFY_TOKEN_INVALID }
        return self.token
      }
      if token != NOTIFY_TOKEN_INVALID {
        _ = notify_cancel(token)
      }
    }

    private func increment() {
      self.lock.withLock { self._count += 1 }
    }
  }
#endif
