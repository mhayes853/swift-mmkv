import Foundation
import MMKVReference

// Writes, with the C++ core, the store files that the library's tests read to check that it
// reads and writes MMKV's format. The files are checked in, so those tests need no C++.
//
//   swift run --package-path Reference GenerateFixtures swift/Tests/SwiftMMKVCoreTests/Fixtures
//
// Run it again after vendoring another version of the core, and keep what each fixture holds in
// step with `StoreFileTests` in swift/Tests/SwiftMMKVCoreTests/FormatTests.swift, which says what it
// expects of each.

guard CommandLine.arguments.count == 2 else {
  FileHandle.standardError.write(Data("usage: GenerateFixtures <fixtures-directory>\n".utf8))
  exit(2)
}
let fixtures = URL(fileURLWithPath: CommandLine.arguments[1])

/// Writes a store with the C++ core, and copies its two files into the fixture called `name`.
func fixture(_ name: String, _ write: (ReferenceStore) -> Void) throws {
  let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("swift-mmkv-fixtures-\(UUID().uuidString)")
  defer { try? FileManager.default.removeItem(at: root) }
  let store = try ReferenceStore(id: "store", directory: root.path)
  write(store)
  store.sync()
  let destination = fixtures.appendingPathComponent(name)
  try? FileManager.default.removeItem(at: destination)
  try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
  for file in ["store", "store.crc"] {
    // Not a copy of the file, which would keep its owner-only permissions.
    try Data(contentsOf: root.appendingPathComponent(file))
      .write(to: destination.appendingPathComponent(file))
  }
  store.close()
}

// One value of every kind the format has.
try fixture("values") { store in
  store.set(true, forKey: "bool-true")
  store.set(false, forKey: "bool-false")
  store.set(Int32.min, forKey: "int32-min")
  store.set(Int32(-1), forKey: "int32-negative")
  store.set(Int32.max, forKey: "int32-max")
  store.set(UInt32.max, forKey: "uint32-max")
  store.set(Int64.min, forKey: "int64-min")
  store.set(Int64.max, forKey: "int64-max")
  store.set(UInt64.max, forKey: "uint64-max")
  store.set(Float(-1.5), forKey: "float")
  store.set(Double.pi, forKey: "double")
  store.set("a string with ✨ in it", forKey: "string")
  store.set("", forKey: "string-empty")
  store.set(bytes: [0, 1, 2, 255], forKey: "bytes")
  store.set(bytes: [], forKey: "bytes-empty")
  store.set(["one", "", "three ✨"], forKey: "strings")
  store.set([String](), forKey: "strings-empty")
  store.set(String(repeating: "x", count: 300), forKey: "long-string")
}

// A value that expires 100 seconds after it was written, and one that never does. The time it
// was written goes beside the store, as the seconds since 1970 just before and just after.
let before = UInt32(Date().timeIntervalSince1970)
try fixture("expiring") { store in
  store.set(42.0, forKey: "expiring", expiresInSeconds: 100)
  store.set("forever", forKey: "forever")
}
let after = UInt32(Date().timeIntervalSince1970)
try Data("\(before) \(after)\n".utf8)
  .write(to: fixtures.appendingPathComponent("expiring/written"))

// Enough overwrites to force full write-backs, which set the sequence and the last confirmed
// size and checksum.
try fixture("overwrites") { store in
  for index in 0..<2_000 {
    store.set(Double(index), forKey: "key-\(index % 10)")
  }
}

// Overwrites and a removal, appended in order.
try fixture("order") { store in
  store.set("first", forKey: "a")
  store.set("second", forKey: "b")
  store.set("third", forKey: "a")
  store.remove("b")
  store.set("fourth", forKey: "c")
}

// Two records, for a test that cuts the second in half.
try fixture("tail") { store in
  store.set("first", forKey: "a")
  store.set("second", forKey: "b")
}

print("Wrote the fixtures to \(fixtures.path)")
