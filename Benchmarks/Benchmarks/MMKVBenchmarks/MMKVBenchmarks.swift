import Benchmark
import Foundation
import MMKVReference
import SwiftMMKV

// Every scenario that both can run is registered twice: `<scenario>/swift` measures the library
// through its public API, and `<scenario>/cxx` measures MMKV's C++ core through its C interface.
// One run compares the two. To compare the library with itself over time, see "Baselines" in
// README.md.
//
// Stores stay open for the rest of the process, so every benchmark opens its stores once, in its
// setup, except the ones that measure opening.

let benchmarks: @Sendable () -> Void = {
  Benchmark.defaultConfiguration = .init(
    metrics: [.wallClock, .throughput, .mallocCountTotal],
    maxDuration: .seconds(2),
    maxIterations: 10_000
  )

  registerBenchmarks(of: MMKVStore.self)
  registerBenchmarks(of: ReferenceStore.self)
  registerTrackingBenchmarks()
}

private func registerBenchmarks<Store: BenchmarkStore>(of store: Store.Type) {
  registerValueBenchmarks(store)
  registerSustainedWriteBenchmarks(store)
  registerOpenBenchmarks(store)
  registerReloadBenchmarks(store)
}

// MARK: - Reads and writes

/// Upstream's `MMKVPerformanceTest.mm` writes and reads 10,000 keys. Here each iteration is
/// 1,000 operations over the same 10,000 keys, and results are per operation.
private func registerValueBenchmarks<Store: BenchmarkStore>(_: Store.Type) {
  let core = Store.name
  let perOperation = Benchmark.Configuration(scalingFactor: .kilo)

  let int32Writes = Fixture<Store>()
  Benchmark("write.int32/\(core)", configuration: perOperation) { benchmark in
    for _ in benchmark.scaledIterations {
      let index = int32Writes.next()
      int32Writes.value.write(Int32(index), forKey: keys[index])
    }
  } setup: {
    int32Writes.value = try openStore()
  }

  // A store with one key. The C++ core rewrites it in place; the library appends, and compacts
  // the file each time it fills.
  let singleKeyWrites = Fixture<Store>()
  Benchmark("write.int32.singleKey/\(core)", configuration: perOperation) { benchmark in
    for _ in benchmark.scaledIterations {
      singleKeyWrites.value.write(Int32(singleKeyWrites.next()), forKey: keys[0])
    }
  } setup: {
    singleKeyWrites.value = try openStore()
  }

  let int32Reads = Fixture<Store>()
  Benchmark("read.int32/\(core)", configuration: perOperation) { benchmark in
    for _ in benchmark.scaledIterations {
      blackHole(int32Reads.value.readInt32(forKey: keys[int32Reads.next()]))
    }
  } setup: {
    int32Reads.value = try openStore(fill: setInt32)
  }

  let stringWrites = Fixture<Store>()
  Benchmark("write.string/\(core)", configuration: perOperation) { benchmark in
    for _ in benchmark.scaledIterations {
      let index = stringWrites.next()
      stringWrites.value.write(strings[index], forKey: keys[index])
    }
  } setup: {
    stringWrites.value = try openStore()
  }

  let encryptedStringWrites = Fixture<Store>()
  Benchmark("write.string.encrypted/\(core)", configuration: perOperation) { benchmark in
    for _ in benchmark.scaledIterations {
      let index = encryptedStringWrites.next()
      encryptedStringWrites.value.write(strings[index], forKey: keys[index])
    }
  } setup: {
    encryptedStringWrites.value = try openStore(encryptionKey: encryptionKey)
  }

  // Upstream's `testGetStringSpeed` in `demo.cpp` measures the same read.
  let stringReads = Fixture<Store>()
  Benchmark("read.string/\(core)", configuration: perOperation) { benchmark in
    for _ in benchmark.scaledIterations {
      blackHole(stringReads.value.readString(forKey: keys[stringReads.next()]))
    }
  } setup: {
    stringReads.value = try openStore(fill: setString)
  }

  // Every operation on a multi-process store takes the file lock and checks the metadata file.
  let multiProcessReads = Fixture<Store>()
  Benchmark("read.string.multiProcess/\(core)", configuration: perOperation) { benchmark in
    for _ in benchmark.scaledIterations {
      let index = multiProcessReads.next()
      blackHole(multiProcessReads.value.readString(forKey: keys[index]))
    }
  } setup: {
    multiProcessReads.value = try openStore(isMultiProcess: true, fill: setString)
  }

  let multiProcessWrites: [(name: String, write: @Sendable (Store, Int) -> Void)] = [
    ("int32", setInt32), ("double", setDouble), ("string", setString)
  ]
  for (name, write) in multiProcessWrites {
    let writes = Fixture<Store>()
    Benchmark("write.\(name).multiProcess/\(core)", configuration: perOperation) { benchmark in
      for _ in benchmark.scaledIterations {
        write(writes.value, writes.next())
      }
    } setup: {
      writes.value = try openStore(isMultiProcess: true)
    }
  }

  // Overwriting a few keys over and over fills the file with stale values, so it is compacted
  // regularly.
  let overwrites = Fixture<Store>()
  Benchmark("write.double.overwrite/\(core)", configuration: perOperation) { benchmark in
    for _ in benchmark.scaledIterations {
      let index = overwrites.next()
      overwrites.value.write(Double(index), forKey: keys[index % 100])
    }
  } setup: {
    overwrites.value = try openStore()
  }

  let enumeration = Fixture<Store>()
  Benchmark("keys/\(core)") { benchmark in
    blackHole(enumeration.value.allKeys)
  } setup: {
    enumeration.value = try openStore(fill: setString)
  }
}

// MARK: - Sustained writes

/// The median of a write misses most of the cost of the full write-backs that keep a store
/// compact, because few writes pay for one. Here one sample is 1,000,000 writes in a row to the
/// same 10,000 keys, which includes every write-back along the way, and the result is the
/// average per write.
private func registerSustainedWriteBenchmarks<Store: BenchmarkStore>(_: Store.Type) {
  let core = Store.name
  let configuration = Benchmark.Configuration(
    metrics: [.wallClock, .mallocCountTotal],
    scalingFactor: .mega,
    maxDuration: .seconds(10),
    maxIterations: 4
  )
  let cases: [(name: String, encryptionKey: String?, write: @Sendable (Store, Int) -> Void)] = [
    ("int32", nil, setInt32),
    ("string", nil, setString),
    ("string.encrypted", encryptionKey, setString)
  ]
  for (name, encryptionKey, write) in cases {
    let writes = Fixture<Store>()
    Benchmark("write.\(name).sustained/\(core)", configuration: configuration) { benchmark in
      for _ in benchmark.scaledIterations {
        write(writes.value, writes.next())
      }
    } setup: {
      writes.value = try openStore(encryptionKey: encryptionKey)
    }
  }
}

// MARK: - Opening

/// Opening a store reads its whole file. Each iteration opens a fresh copy of a store holding
/// 10,000 strings, because a store that is already open is not loaded again.
private func registerOpenBenchmarks<Store: BenchmarkStore>(_: Store.Type) {
  let configuration = Benchmark.Configuration(maxIterations: 200)
  let cases: [(name: String, encryptionKey: String?)] = [
    ("open.plain", nil),
    ("open.encrypted", encryptionKey)
  ]
  for (name, encryptionKey) in cases {
    let template = Fixture<String>()
    Benchmark("\(name)/\(Store.name)", configuration: configuration) { benchmark in
      let copy = temporaryDirectory()
      for file in ["store", "store.crc"] {
        try FileManager.default.copyItem(
          atPath: "\(template.value!)/\(file)",
          toPath: "\(copy)/\(file)"
        )
      }
      benchmark.startMeasurement()
      let store: Store = try openStore(rootDirectory: copy, encryptionKey: encryptionKey)
      blackHole(store.keyCount)
      benchmark.stopMeasurement()
    } setup: {
      let directory = temporaryDirectory()
      let store: Store = try openStore(
        rootDirectory: directory,
        encryptionKey: encryptionKey,
        fill: setString
      )
      store.flush()
      template.value = directory
    }
  }
}

// MARK: - Reloading

/// Two instances over the same files stand in for two processes. The writer changes the file,
/// and the measurement is the reader's next operation, which notices the change and reloads.
private func registerReloadBenchmarks<Store: BenchmarkStore>(_: Store.Type) {
  // The writer appends one value, so the reader only reads what was appended.
  let append = Fixture<(reader: Store, writer: Store)>()
  Benchmark("reload.append/\(Store.name)") { benchmark in
    let index = append.next()
    append.value.writer.write(Double(index), forKey: keys[index % 10])
    benchmark.startMeasurement()
    blackHole(append.value.reader.readDouble(forKey: keys[index % 10]))
    benchmark.stopMeasurement()
  } setup: {
    append.value = try openLinkedStores()
  }

  // The writer clears the file and writes 1,000 values, so the reader reloads all of them.
  let full = Fixture<(reader: Store, writer: Store)>()
  Benchmark("reload.full/\(Store.name)", configuration: .init(maxIterations: 1_000)) { benchmark in
    full.value.writer.clear(keepingCapacity: true)
    for index in 0..<1_000 {
      full.value.writer.write(strings[index], forKey: keys[index])
    }
    benchmark.startMeasurement()
    blackHole(full.value.reader.keyCount)
    benchmark.stopMeasurement()
  } setup: {
    full.value = try openLinkedStores()
  }
}

// MARK: - Tracking changed keys

/// What listeners cost, which only the library has. While something listens to a multi-process
/// store, the store keeps a fingerprint of every value, to tell which keys another process
/// changed.
///
/// Each value type is written to a single-process store with a listener, and to a multi-process
/// store with one, which separates telling the listener from fingerprinting. Compare them with
/// `write.<type>/swift` and `write.<type>.multiProcess/swift`, which have no listener. A full
/// reload is measured with a listener too, which fingerprints every value and compares them
/// with the ones from before.
private func registerTrackingBenchmarks() {
  let perOperation = Benchmark.Configuration(scalingFactor: .kilo)
  let values: [(name: String, write: @Sendable (MMKVStore, Int) -> Void)] = [
    ("int32", setInt32), ("double", setDouble), ("string", setString)
  ]
  for (name, write) in values {
    // A single-process store keeps no fingerprints, so this is the cost of telling a listener.
    let subscribed = Fixture<(store: MMKVStore, subscription: MMKVSubscription)>()
    Benchmark("write.\(name).subscribed/swift", configuration: perOperation) { benchmark in
      for _ in benchmark.scaledIterations {
        write(subscribed.value.store, subscribed.next())
      }
    } setup: {
      let store: MMKVStore = try openStore(fill: write)
      subscribed.value = (store, store.subscribe { blackHole($0) })
    }

    let tracked = Fixture<(store: MMKVStore, subscription: MMKVSubscription)>()
    Benchmark("write.\(name).tracked/swift", configuration: perOperation) { benchmark in
      for _ in benchmark.scaledIterations {
        write(tracked.value.store, tracked.next())
      }
    } setup: {
      let store: MMKVStore = try openStore(isMultiProcess: true, fill: write)
      tracked.value = (store, store.subscribe { blackHole($0) })
    }

    // The writer clears the file and writes the same 1,000 values again, so the reader reloads
    // and compares every value, and finds none changed.
    let reload = Fixture<
      (stores: (reader: MMKVStore, writer: MMKVStore), subscription: MMKVSubscription)
    >()
    Benchmark(
      "reload.full.\(name).tracked/swift",
      configuration: .init(maxIterations: 1_000)
    ) { benchmark in
      let writer = reload.value.stores.writer
      writer.clear(keepingCapacity: true)
      for index in 0..<1_000 {
        write(writer, index)
      }
      benchmark.startMeasurement()
      blackHole(reload.value.stores.reader.keyCount)
      benchmark.stopMeasurement()
    } setup: {
      let stores: (reader: MMKVStore, writer: MMKVStore) = try openLinkedStores()
      for index in 0..<1_000 {
        write(stores.writer, index)
      }
      reload.value = (stores, stores.reader.subscribe { blackHole($0) })
    }
  }
}

// MARK: - Support

private let keyCount = 10_000
private let keys = (0..<keyCount).map { "key-\($0)" }
private let strings = (0..<keyCount).map { "a string value that is not very long, number \($0)" }
private let encryptionKey = "benchmark-key"

// Each writes the value of one key, to fill a store with every key.

@Sendable private func setInt32<Store: BenchmarkStore>(in store: Store, at index: Int) {
  store.write(Int32(index), forKey: keys[index])
}

@Sendable private func setDouble<Store: BenchmarkStore>(in store: Store, at index: Int) {
  store.write(Double(index) + 0.5, forKey: keys[index])
}

@Sendable private func setString<Store: BenchmarkStore>(in store: Store, at index: Int) {
  store.write(strings[index], forKey: keys[index])
}

/// Holds what a benchmark's setup prepares for its closure, and a counter that cycles through
/// the keys.
private final class Fixture<Value>: @unchecked Sendable {
  var value: Value!
  private var counter = 0

  func next() -> Int {
    defer { self.counter = (self.counter + 1) % keyCount }
    return self.counter
  }
}

private func temporaryDirectory() -> String {
  let directory = FileManager.default.temporaryDirectory
    .appendingPathComponent("swift-mmkv-benchmarks")
    .appendingPathComponent(UUID().uuidString)
  try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  return directory.path
}

/// Opens a store, and writes every key with `fill` when one is given.
private func openStore<Store: BenchmarkStore>(
  id: String = "store",
  rootDirectory: String = temporaryDirectory(),
  isMultiProcess: Bool = false,
  encryptionKey: String? = nil,
  fill: ((Store, Int) -> Void)? = nil
) throws -> Store {
  let store = try Store.open(
    id: id,
    rootDirectory: rootDirectory,
    isMultiProcess: isMultiProcess,
    encryptionKey: encryptionKey
  )
  if let fill {
    for index in 0..<keyCount {
      fill(store, index)
    }
  }
  return store
}

/// Opens one pair of files under two identifiers, the second being hard links to the first, so
/// that each gets an instance of its own, as two processes would.
private func openLinkedStores<Store: BenchmarkStore>() throws -> (reader: Store, writer: Store) {
  let directory = temporaryDirectory()
  let writer: Store = try openStore(id: "writer", rootDirectory: directory, isMultiProcess: true)
  _ = writer.keyCount
  for suffix in ["", ".crc"] {
    try FileManager.default.linkItem(
      atPath: "\(directory)/writer\(suffix)",
      toPath: "\(directory)/reader\(suffix)"
    )
  }
  let reader: Store = try openStore(id: "reader", rootDirectory: directory, isMultiProcess: true)
  return (reader, writer)
}
