#if canImport(Observation)
  import Observation
  import MHKV
  import Synchronization
  import Testing

  @Suite struct MMKVSuspensionObservationTests {
    @available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
    final class Changes: Sendable {
      private let storage = Mutex(0)

      var count: Int { self.storage.withLock { $0 } }

      /// Reads `isSuspended` and counts the next change to it.
      func track(_ store: MMKVStore) {
        withObservationTracking {
          _ = store.isSuspended
        } onChange: {
          self.storage.withLock { $0 += 1 }
        }
      }
    }

    @available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
    @Test func `A Store Is Observable`() throws {
      func isObservable(_ value: some Observable) -> Bool { true }

      #expect(isObservable(try makeStore()))
    }

    @available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
    @Test(.needsFileLocks) func `Suspending And Resuming A Store Are Observed`() throws {
      let store = try makeStore(mode: .multiProcess)
      let changes = Changes()

      changes.track(store)
      #expect(changes.count == 0)
      store.suspend()
      #expect(changes.count == 1)
      #expect(store.isSuspended)

      changes.track(store)
      store.resume()
      #expect(changes.count == 2)
      #expect(!store.isSuspended)
    }

    @available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
    final class Closures: Sendable {
      private let storage = Mutex(0)

      var count: Int { self.storage.withLock { $0 } }

      /// Reads `isClosed` and counts the next change to it.
      func track(_ store: MMKVStore) {
        withObservationTracking {
          _ = store.isClosed
        } onChange: {
          self.storage.withLock { $0 += 1 }
        }
      }
    }

    @available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
    @Test func `Closing A Store Is Observed`() throws {
      let store = try makeStore()
      let closures = Closures()

      closures.track(store)
      #expect(closures.count == 0)
      store.close()
      #expect(closures.count == 1)
      #expect(store.isClosed)
    }

    @available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
    @Test func `Closing A Closed Store Is Not Observed`() throws {
      let store = try makeStore()
      let closures = Closures()
      store.close()

      closures.track(store)
      store.close()
      #expect(closures.count == 0)
    }

    @available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
    @Test func `Closing Is Observed Through Every Store Over The Same Files`() throws {
      let rootDirectory = temporaryRootDirectory()
      let first = try makeStore(id: "shared", rootDirectory: rootDirectory)
      let second = try makeStore(id: "shared", rootDirectory: rootDirectory)
      let closures = Closures()

      closures.track(second)
      first.close()
      #expect(closures.count == 1)
    }

    @available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
    @Test(.needsFileLocks) func `Closing A Suspended Store Is Observed As No Longer Suspended`()
      throws
    {
      let store = try makeStore(mode: .multiProcess)
      let changes = Changes()
      store.suspend()

      changes.track(store)
      store.close()
      #expect(changes.count == 1)
      #expect(!store.isSuspended)
    }

    @available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
    @Test(.needsFileLocks)
    func `Closing A Store That Is Not Suspended Is Not Observed As A Suspension`() throws {
      let store = try makeStore(mode: .multiProcess)
      let changes = Changes()

      changes.track(store)
      store.close()
      #expect(changes.count == 0)
    }

    @available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
    @Test(.needsFileLocks) func `Suspending A Suspended Store Is Not Observed`() throws {
      let store = try makeStore(mode: .multiProcess)
      let changes = Changes()
      store.suspend()

      changes.track(store)
      store.suspend()
      #expect(changes.count == 0)

      store.resume()
      #expect(changes.count == 1)
      changes.track(store)
      store.resume()
      #expect(changes.count == 1)
    }

    @available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
    @Test(.needsFileLocks) func `Every Store Over The Same Files Is Observed Together`() throws {
      let rootDirectory = temporaryRootDirectory()
      let first = try makeStore(rootDirectory: rootDirectory, mode: .multiProcess)
      let second = try makeStore(rootDirectory: rootDirectory, mode: .multiProcess)
      let changes = Changes()

      changes.track(first)
      second.suspend()

      #expect(changes.count == 1)
      #expect(first.isSuspended)
      second.resume()
    }

    @available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
    @Test(.needsFileLocks) func `Writing A Value Is Not Observed`() throws {
      let store = try makeStore(mode: .multiProcess)
      let changes = Changes()

      changes.track(store)
      store.set("blob", forKey: "username")

      #expect(changes.count == 0)
    }

    @available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
    @Test func `A Single Process Store Is Never Observed To Change`() throws {
      let store = try makeStore()
      let changes = Changes()

      changes.track(store)
      store.suspend()
      store.resume()

      #expect(changes.count == 0)
      #expect(!store.isSuspended)
    }
  }
#endif
