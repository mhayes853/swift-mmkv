#if canImport(Darwin)
  import Darwin
#elseif canImport(Android)
  import Android
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(WASILibc)
  import WASILibc
#endif

// A file mapped into memory, from MemoryFile.h and MemoryFile.cpp.

/// A file mapped into memory with `MAP_SHARED`, whose size is always a whole number of pages.
///
/// A "mayfly" file closes its descriptor as soon as it is mapped and reopens it only when it
/// needs one, as MMKV does for every data file and for the metadata file of a single-process
/// store. A multi-process store keeps its metadata file open, because its file lock lives on that
/// descriptor.
///
/// WASI cannot map files, so there the memory is a copy of the file. Whoever changes it says so with
/// ``didChange(_:)``, and ``writeBack()`` writes the changed bytes to the file, whose descriptor
/// stays open for that.
///
/// Not thread-safe: a store keeps its files in the state its lock owns.
struct MemoryFile: ~Copyable {
  let path: String
  let isReadOnly: Bool
  let isMayflyFD: Bool
  private var fileSystem: FileSystem
  private var descriptor: Int32 = -1

  // Only a file with a persistent descriptor can hold a lock between operations.
  private var fileLock: FileLock?
  #if os(Android)
    // Android MMKV also takes a byte-range lock for migration from legacy hashed paths.
    // The ordinary process lock above uses flock on every platform.
    private var migrationLock: FileLock?
  #endif

  mutating func lock(_ type: LockType) -> Bool {
    if !self.isFileValid { self.reloadFromFile() }
    return self.isFileValid && self.fileLock?.lock(type) == true
  }

  func unlock(_ type: LockType) {
    self.fileLock?.unlock(type)
  }

  /// The mapping, or `nil` if the file is not mapped.
  private(set) var memory: UnsafeMutableRawPointer?

  /// The size of the mapping, which is the file's size when it was last mapped.
  private(set) var size = 0

  #if os(WASI)
    /// The bytes that hold every change the file does not have yet.
    private var changedBytes: Range<Int>?
  #endif

  init(
    path: String,
    expectedCapacity: Int = 0,
    isReadOnly: Bool,
    isMayflyFD: Bool,
    fileSystem: FileSystem = .live
  ) {
    self.path = path
    self.isReadOnly = isReadOnly
    #if os(WASI)
      self.isMayflyFD = false
    #else
      self.isMayflyFD = isMayflyFD
    #endif
    self.fileSystem = fileSystem
    self.reloadFromFile(expectedCapacity: expectedCapacity)
  }

  deinit {
    if let memory = self.memory {
      _ = self.fileSystem.munmap(memory, self.size)
    }
    if let fileLock = self.fileLock, fileLock.isHeld { fileLock.destroyAndUnlock() }
    #if os(Android)
      self.migrationLock?.destroyAndUnlock()
    #endif
    if self.descriptor >= 0 {
      _ = self.fileSystem.close(self.descriptor)
    }
  }

  var isFileValid: Bool {
    (self.isMayflyFD || self.descriptor >= 0) && self.size > 0 && self.memory != nil
  }

  /// The open descriptor, opening a mayfly file's again if needed (`getFd`).
  var fileDescriptor: Int32 {
    mutating get {
      if self.isMayflyFD {
        _ = self.openIfNeeded()
      }
      return self.descriptor
    }
  }

  /// The size of the file on disk, which another process may have changed since it was mapped.
  var actualFileSize: Int {
    if !self.isMayflyFD && self.descriptor < 0 {
      return 0
    }
    if self.descriptor >= 0 {
      return self.fileSystem.fileSize(self.descriptor) ?? 0
    }
    return self.fileSystem.fileSizeAtPath(self.path) ?? 0
  }

  private mutating func openIfNeeded() -> Bool {
    guard self.descriptor < 0 else { return true }
    let flags = O_CLOEXEC | (self.isReadOnly ? O_RDONLY : O_RDWR | O_CREAT)
    self.descriptor = self.fileSystem.open(self.path, flags, S_IRWXU)
    return self.descriptor >= 0
  }

  mutating func cleanMayflyFD() {
    if self.isMayflyFD && self.descriptor >= 0 {
      self.closeDescriptor()
    }
  }

  private mutating func closeDescriptor() {
    guard self.descriptor >= 0 else { return }
    self.fileLock = nil
    #if os(Android)
      self.migrationLock = nil
    #endif
    _ = self.fileSystem.close(self.descriptor)
    self.descriptor = -1
  }

  /// Resizes the file to `size` rounded up to a whole number of pages, zero-fills what it grew
  /// by, and maps it again.
  ///
  /// - Parameter fileLock: A lock on this file's descriptor to release before a mayfly descriptor
  ///   is closed.
  /// - Returns: Whether the file has its new size and is mapped. On failure the file keeps its
  ///   old size.
  @discardableResult
  mutating func truncate(to newSize: Int, fileLock: FileLock? = nil) -> Bool {
    if self.isMayflyFD {
      _ = self.openIfNeeded()
    }
    guard self.descriptor >= 0 else { return false }
    if newSize == self.size {
      return true
    }
    if self.isReadOnly {
      return false
    }
    #if os(WASI)
      guard self.writeBack() else { return false }
    #endif
    let oldSize = self.size
    let size = max(pageSize, roundUp(newSize, toMultipleOf: pageSize))
    self.size = size
    guard self.fileSystem.ftruncate(self.descriptor, off_t(size)) == 0 else {
      self.size = oldSize
      return false
    }
    if size > oldSize && !self.zeroFill(from: oldSize, count: size - oldSize) {
      self.size = oldSize
      _ = self.fileSystem.ftruncate(self.descriptor, off_t(oldSize))
      return false
    }
    if let memory = self.memory {
      _ = self.fileSystem.munmap(memory, oldSize)
    }
    return self.mapOrCleanUp(fileLock: fileLock)
  }

  private func zeroFill(from start: Int, count: Int) -> Bool {
    guard self.fileSystem.lseek(self.descriptor, off_t(start), SEEK_SET) >= 0 else { return false }
    let zeros = [UInt8](repeating: 0, count: 4_096)
    var remaining = count
    while remaining > 0 {
      let written = zeros.withUnsafeBytes {
        self.fileSystem.write(self.descriptor, $0.baseAddress!, min(remaining, $0.count))
      }
      if written < 0 && errno == EINTR {
        continue
      }
      guard written > 0 else { return false }
      remaining -= written
    }
    return true
  }

  /// Records that `bytes` of the memory changed. A mapping needs no telling.
  @inline(__always)
  mutating func didChange(_ bytes: Range<Int>) {
    #if os(WASI)
      let changed = self.changedBytes ?? bytes
      self.changedBytes =
        min(changed.lowerBound, bytes.lowerBound)..<max(changed.upperBound, bytes.upperBound)
    #endif
  }

  #if os(WASI)
    /// Writes what changed in the memory to the file.
    ///
    /// - Returns: Whether the file has every change. What could not be written stays recorded, so
    ///   the next call tries again.
    mutating func writeBack() -> Bool {
      guard let changedBytes = self.changedBytes else { return true }
      guard let memory = self.memory else { return false }
      let bytes = UnsafeRawBufferPointer(
        start: memory + changedBytes.lowerBound,
        count: changedBytes.count
      )
      let position = off_t(changedBytes.lowerBound)
      guard self.fileSystem.lseek(self.descriptor, position, SEEK_SET) == position,
        self.fileSystem.writeAll(self.descriptor, bytes)
      else {
        Log.error("fail to write [\(self.path)], errno: \(errno)")
        return false
      }
      self.changedBytes = nil
      return true
    }
  #endif

  @discardableResult
  mutating func msync(synchronously: Bool) -> Bool {
    if self.isReadOnly {
      return true
    }
    guard let memory = self.memory else { return false }
    #if os(WASI)
      guard self.writeBack() else { return false }
    #endif
    return self.fileSystem.msync(memory, self.size, synchronously ? MS_SYNC : MS_ASYNC) == 0
  }

  /// Interrupt only this mapping, and only after the underlying system call succeeds.
  mutating func interruptAfterNextFlush(_ interrupt: @escaping @Sendable () -> Never) {
    let flush = self.fileSystem.flushToDrive
    self.fileSystem.flushToDrive = { descriptor in
      let result = flush(descriptor)
      if result == 0 { interrupt() }
      return result
    }
  }

  /// Writes the mapped memory to the file and has the drive write it out, so that it survives a
  /// loss of power.
  @discardableResult
  mutating func syncToDrive() -> Bool {
    guard self.msync(synchronously: true) else { return false }
    if self.isReadOnly {
      return true
    }
    let descriptor = self.fileDescriptor
    defer { self.cleanMayflyFD() }
    return descriptor >= 0 && self.fileSystem.flushToDrive(descriptor) == 0
  }

  private mutating func mapOrCleanUp(fileLock: FileLock?) -> Bool {
    let protection = self.isReadOnly ? PROT_READ : PROT_READ | PROT_WRITE
    // The old address is a hint, so a remapped file tends to stay where it was.
    guard let memory = self.fileSystem.mmap(self.memory, self.size, protection, self.descriptor)
    else {
      // The surrounding reload still has deferred unlocks. Invalidate their descriptor
      // before close can make its number available to another file.
      fileLock?.destroyAndUnlock()
      self.memory = nil
      self.clearMemoryCache()
      return false
    }
    self.memory = memory
    if self.isMayflyFD, let fileLock {
      fileLock.destroyAndUnlock()
    }
    self.cleanMayflyFD()
    return true
  }

  /// Maps the file, first growing it to `expectedCapacity` rounded up to a whole number of pages,
  /// and at least one page, unless it is read-only.
  ///
  /// The data file's own descriptor is locked while this happens, shared to read its size and
  /// exclusive to grow it, so two copies of MMKV opening the same file do not both resize it.
  mutating func reloadFromFile(expectedCapacity: Int = 0) {
    guard self.fileLock?.isHeld != true else { return }
    if self.isFileValid {
      self.clearMemoryCache()
    }
    guard self.openIfNeeded() else { return }
    let fileLock = FileLock(descriptor: self.descriptor, fileSystem: self.fileSystem)
    if !self.isMayflyFD {
      self.fileLock = fileLock
      #if os(Android)
        // Keep Android's migration lock for exactly the lifetime of this descriptor.
        if self.migrationLock == nil {
          let migration = FileLock(
            descriptor: self.descriptor,
            kind: .openFileDescription(start: 2, length: 3),
            fileSystem: self.fileSystem
          )
          guard migration.tryLock(.shared).locked else { return }
          self.migrationLock = migration
        }
      #endif
    }
    guard fileLock.lock(.shared) else { return }
    defer { fileLock.unlock(.shared) }
    // An unknown size must never make an existing file look empty to truncate and zeroFill.
    guard let size = self.fileSystem.fileSize(self.descriptor) else { return }
    self.size = size
    let expectedSize = max(pageSize, roundUp(expectedCapacity, toMultipleOf: pageSize))
    if !self.isReadOnly && (self.size < expectedSize || self.size % pageSize != 0) {
      guard fileLock.lock(.exclusive) else { return }
      defer { fileLock.unlock(.exclusive) }
      // Upgrading can release the shared lock. Another opener may have grown and written the
      // file in the meantime, so neither truncation nor zero filling can use the old size.
      guard let currentSize = self.fileSystem.fileSize(self.descriptor) else { return }
      self.size = currentSize
      let roundSize = max(expectedSize, roundUp(currentSize, toMultipleOf: pageSize))
      if roundSize > currentSize {
        self.truncate(to: roundSize, fileLock: fileLock)
        return
      }
    }
    _ = self.mapOrCleanUp(fileLock: fileLock)
  }

  /// Maps the file again at its size on disk, which another process may have made smaller than
  /// the mapping.
  ///
  /// - Returns: Whether the file is mapped.
  @discardableResult
  mutating func remapToFileSize() -> Bool {
    guard self.openIfNeeded() else { return false }
    guard let size = self.fileSystem.fileSize(self.descriptor), size > 0 else {
      self.clearMemoryCache()
      return false
    }
    #if os(WASI)
      guard self.writeBack() else { return false }
    #endif
    if let memory = self.memory {
      _ = self.fileSystem.munmap(memory, self.size)
    }
    self.size = size
    return self.mapOrCleanUp(fileLock: nil)
  }

  /// Unmaps the file and closes its descriptor (`clearMemoryCache` and `doCleanMemoryCache`).
  mutating func clearMemoryCache() {
    #if os(WASI)
      _ = self.writeBack()
      self.changedBytes = nil
    #endif
    if let memory = self.memory {
      _ = self.fileSystem.munmap(memory, self.size)
    }
    self.memory = nil
    self.closeDescriptor()
    self.size = 0
  }
}
