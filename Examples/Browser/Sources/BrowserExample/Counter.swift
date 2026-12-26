import MHKV

// `/mmkv` is where `web/worker.js` puts the pool of files.
private let store = Result { () throws(MMKVError) in
  try MMKVStore(
    MMKVConfiguration(directory: MMKVDirectory(path: "/mmkv"), mode: .singleProcess)
  )
}

/// Opens the store, and returns whether it could.
@_expose(wasm, "open")
@_cdecl("counter_open")
public func open() -> Bool {
  do {
    _ = try store.get()
    return true
  } catch {
    print("The store could not be opened: \(error)")
    return false
  }
}

@_expose(wasm, "count")
@_cdecl("counter_count")
public func count() -> Int32 {
  (try? store.get())?.value(forKey: "count", as: Int32.self) ?? 0
}

/// Adds one to the count `times` times, writing it to the store each time.
@_expose(wasm, "increment")
@_cdecl("counter_increment")
public func increment(times: Int32) -> Bool {
  guard let store = try? store.get() else { return false }
  for _ in 0..<times {
    guard store.set(count() &+ 1, forKey: "count") else { return false }
  }
  return true
}
