import Testing

// What a test can need that not every platform has. A test that asks for one of these is skipped
// where it is missing.

extension Trait where Self == ConditionTrait {
  /// For a test that opens a store in multi-process mode, or takes a file lock.
  static var needsFileLocks: Self { .disabled(if: isWASI, "WASI has no file locks.") }

  /// For a test that starts a thread, or waits for one.
  static var needsThreads: Self { .disabled(if: isWASI, "WASI has no threads.") }

  /// For a test of what only a file that is mapped into memory does.
  static var needsMappings: Self { .disabled(if: isWASI, "WASI cannot map files.") }
}

/// Whether making a file durable flushes its directory too.
var flushesDirectories: Bool { !isWASI }

private var isWASI: Bool {
  #if os(WASI)
    true
  #else
    false
  #endif
}
