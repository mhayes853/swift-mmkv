import Foundation
import MHKV
import Testing

@Suite struct MMKVStoreAccessTests {
  @Test(arguments: MMKVConfiguration.Mode.available, [false, true])
  func `Handles Must Agree On Read Only Access Until Close`(
    mode: MMKVConfiguration.Mode,
    isReadOnly: Bool
  ) throws {
    var configuration = MMKVConfiguration.temporary()
    configuration.mode = mode
    let seed = try MMKVStore(configuration)
    seed.set("original", forKey: "key")
    seed.close()

    configuration.isReadOnly = isReadOnly
    let first = try MMKVStore(configuration)
    let recorder = ChangeRecorder()
    let subscription = first.subscribe(recorder.record)
    defer { subscription.cancel() }

    var conflicting = configuration
    conflicting.isReadOnly.toggle()
    let error = expectError(.openFailed) { try MMKVStore(conflicting) }
    let access = isReadOnly ? "read-only" : "writable"
    #expect(error?.message.contains("already open as \(access)") == true)
    #expect(first.value(forKey: "key", as: String.self) == "original")
    #expect(recorder.all.isEmpty)

    let second = try MMKVStore(configuration)
    #expect(second.set("changed", forKey: "key") == !isReadOnly)
    #expect(first.value(forKey: "key", as: String.self) == (isReadOnly ? "original" : "changed"))
    #expect(recorder.all == (isReadOnly ? [] : [.key("key")]))
    first.close()
    #expect(second.isClosed)

    let reopened = try MMKVStore(conflicting)
    defer { reopened.close() }
    #expect(reopened.set("new", forKey: "key") == isReadOnly)
  }

  @Test func `A Rejected Writable Open Leaves A Missing Directory Alone`() throws {
    let path = temporaryRootDirectory() + "/missing"
    let reader = try makeStore(rootDirectory: path, isReadOnly: true)
    defer { reader.close() }

    expectError(.openFailed) { try makeStore(rootDirectory: path) }
    #expect(!FileManager.default.fileExists(atPath: path))
  }

  @Test func `Only One Of Two Conflicting Concurrent Opens Succeeds`() async throws {
    let configuration = MMKVConfiguration.temporary()
    let seed = try MMKVStore(configuration)
    seed.set("original", forKey: "key")
    seed.close()

    let opened = ValueRecorder<MMKVStore>()
    await withTaskGroup(of: Void.self) { group in
      for isReadOnly in [false, true] {
        group.addTask {
          var options = configuration
          options.isReadOnly = isReadOnly
          do throws(MMKVError) {
            opened.record(try MMKVStore(options))
          } catch {
            #expect(error.code == .openFailed)
          }
        }
      }
    }
    defer { opened.all.first?.close() }
    #expect(opened.all.count == 1)
  }
}
