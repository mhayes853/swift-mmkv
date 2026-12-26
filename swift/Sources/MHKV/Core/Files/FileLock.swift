import CMHKVCrypto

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

// MMKV's inter-process locks, from InterProcessLock.h, InterProcessLock.cpp, and
// InterProcessLock_Android.cpp.

enum LockType {
  case shared
  case exclusive
}

/// A lock on an open file that excludes other processes, and other copies of MMKV in this
/// process, counting nested shared and exclusive locks as `FileLock` does.
///
/// Taking an exclusive lock while holding a shared one upgrades it, and releasing the last
/// exclusive lock while shared ones remain downgrades it back. While upgrading, the shared lock
/// is given up first if the exclusive one cannot be had at once, to avoid two upgraders
/// deadlocking.
///
/// The kind of lock must match what every other copy of MMKV takes on the same file, because
/// `flock` and `fcntl` locks do not see each other on Linux.
final class FileLock {
  enum Kind {
    /// `flock` on the whole file. MMKV's lock for every store.
    case flock
    #if os(Linux) || os(Android)
      /// An open file description lock (`F_OFD_SETLK`) on a byte range, which Android's MMKV uses
      /// for its process mode and file migration locks.
      case openFileDescription(start: Int, length: Int)
    #endif
  }

  private var descriptor: Int32
  private let kind: Kind
  private let fileSystem: FileSystem
  private var sharedLockCount = 0
  private var exclusiveLockCount = 0

  init(descriptor: Int32, kind: Kind = .flock, fileSystem: FileSystem = .live) {
    self.descriptor = descriptor
    self.kind = kind
    self.fileSystem = fileSystem
  }

  deinit {
    guard self.isValid else { return }
    if self.exclusiveLockCount > 0 || self.sharedLockCount > 0 {
      self.sharedLockCount = 0
      self.exclusiveLockCount = 0
      _ = self.platformUnlock(toShared: false)
    }
  }

  private var isValid: Bool {
    self.descriptor >= 0
  }

  @discardableResult
  func lock(_ type: LockType) -> Bool {
    self.doLock(type, wait: true).locked
  }

  /// Takes the lock only if it is free.
  ///
  /// - Returns: Whether it was taken, and whether failing to take it was because another holder
  ///   has it, so that trying again later might succeed.
  func tryLock(_ type: LockType) -> (locked: Bool, tryAgain: Bool) {
    self.doLock(type, wait: false)
  }

  private func doLock(_ type: LockType, wait: Bool) -> (locked: Bool, tryAgain: Bool) {
    guard self.isValid else { return (false, false) }
    var unlockFirstIfNeeded = false
    switch type {
    case .shared:
      // A shared lock must not break any existing lock.
      if self.sharedLockCount > 0 || self.exclusiveLockCount > 0 {
        self.sharedLockCount += 1
        return (true, false)
      }
    case .exclusive:
      if self.exclusiveLockCount > 0 {
        self.exclusiveLockCount += 1
        return (true, false)
      }
      // Avoid deadlocking with another process upgrading at the same time.
      if self.sharedLockCount > 0 {
        unlockFirstIfNeeded = true
      }
    }
    let result = self.platformLock(type, wait: wait, unlockFirstIfNeeded: unlockFirstIfNeeded)
    if result.locked {
      switch type {
      case .shared: self.sharedLockCount += 1
      case .exclusive: self.exclusiveLockCount += 1
      }
    }
    return result
  }

  @discardableResult
  func unlock(_ type: LockType) -> Bool {
    guard self.isValid else { return false }
    var unlockToShared = false
    switch type {
    case .shared:
      guard self.sharedLockCount > 0 else { return false }
      if self.sharedLockCount > 1 || self.exclusiveLockCount > 0 {
        self.sharedLockCount -= 1
        return true
      }
    case .exclusive:
      guard self.exclusiveLockCount > 0 else { return false }
      if self.exclusiveLockCount > 1 {
        self.exclusiveLockCount -= 1
        return true
      }
      // Restore the shared lock once every exclusive lock is released.
      if self.sharedLockCount > 0 {
        unlockToShared = true
      }
    }
    let didUnlock = self.platformUnlock(toShared: unlockToShared)
    if didUnlock {
      switch type {
      case .shared: self.sharedLockCount -= 1
      case .exclusive: self.exclusiveLockCount -= 1
      }
    }
    return didUnlock
  }

  /// Releases everything and forgets the descriptor, which is about to be closed.
  func destroyAndUnlock() {
    _ = self.platformUnlock(toShared: false)
    self.sharedLockCount = 0
    self.exclusiveLockCount = 0
    self.descriptor = -1
  }

  var isHeld: Bool { self.sharedLockCount > 0 || self.exclusiveLockCount > 0 }

  // MARK: Platform

  private func applyFlock(_ operation: Int32) -> Int32 {
    var result: Int32
    repeat {
      result = self.fileSystem.flock(self.descriptor, operation)
    } while result == -1 && errno == EINTR
    return result
  }

  private func platformLock(
    _ type: LockType,
    wait: Bool,
    unlockFirstIfNeeded: Bool
  ) -> (locked: Bool, tryAgain: Bool) {
    switch self.kind {
    case .flock:
      let operation = type == .shared ? LOCK_SH : LOCK_EX
      if unlockFirstIfNeeded {
        if self.applyFlock(operation | LOCK_NB) == 0 {
          return (true, false)
        }
        guard errno == EWOULDBLOCK else {
          // A failed flock conversion can drop the shared lock.
          if self.applyFlock(LOCK_SH) != 0 { self.sharedLockCount = 0 }
          return (false, false)
        }
        // Give up the shared lock so that another process upgrading can proceed.
        _ = self.applyFlock(LOCK_UN)
      }
      if self.applyFlock(wait ? operation : operation | LOCK_NB) == 0 {
        return (true, false)
      }
      let tryAgain = errno == EWOULDBLOCK
      if unlockFirstIfNeeded {
        // Take the shared lock back.
        if self.applyFlock(LOCK_SH) != 0 { self.sharedLockCount = 0 }
      }
      return (false, tryAgain)
    #if os(Linux) || os(Android)
      case .openFileDescription(let start, let length):
        let lockType = Int16(type == .shared ? F_RDLCK : F_WRLCK)
        if unlockFirstIfNeeded {
          if self.fcntl(ofdSetLock, lockType, start, length) == 0 {
            return (true, false)
          }
          _ = self.fcntl(ofdSetLock, Int16(F_UNLCK), start, length)
        }
        let command = wait ? ofdSetLockWait : ofdSetLock
        if self.fcntl(command, lockType, start, length) == 0 {
          return (true, false)
        }
        let tryAgain = errno == EAGAIN
        if unlockFirstIfNeeded {
          _ = self.fcntl(command, Int16(F_RDLCK), start, length)
        }
        return (false, tryAgain)
    #endif
    }
  }

  private func platformUnlock(toShared: Bool) -> Bool {
    switch self.kind {
    case .flock:
      return self.applyFlock(toShared ? LOCK_SH : LOCK_UN) == 0
    #if os(Linux) || os(Android)
      case .openFileDescription(let start, let length):
        let lockType = Int16(toShared ? F_RDLCK : F_UNLCK)
        return self.fcntl(ofdSetLock, lockType, start, length) == 0
    #endif
    }
  }

  #if os(Linux) || os(Android)
    private func fcntl(_ command: Int32, _ type: Int16, _ start: Int, _ length: Int) -> Int32 {
      var info = flock()
      info.l_type = type
      info.l_whence = Int16(SEEK_SET)
      info.l_start = off_t(start)
      info.l_len = off_t(length)
      info.l_pid = 0
      return withUnsafeMutablePointer(to: &info) {
        var result: Int32
        repeat {
          result = fcntlLock(self.descriptor, command, $0)
        } while result == -1 && errno == EINTR
        return result
      }
    }
  #endif
}

#if os(Linux) || os(Android)
  // The Linux values of the open file description lock commands, which not every C library
  // exposes to Swift.
  private let ofdSetLock: Int32 = 37
  private let ofdSetLockWait: Int32 = 38

  // `fcntl` is variadic, so Swift cannot call it with a pointer argument directly.
  @_silgen_name("fcntl")
  private func fcntlLock(
    _ descriptor: Int32,
    _ command: Int32,
    _ info: UnsafeMutablePointer<flock>
  ) -> Int32
#endif

/// A recursive mutex, MMKV's `ThreadLock`.
final class ThreadLock: @unchecked Sendable {
  private let rawLock: UnsafeMutablePointer<mhkv_recursive_lock>

  init() {
    self.rawLock = .allocate(capacity: 1)
    mhkv_recursive_lock_init(self.rawLock)
  }

  deinit {
    mhkv_recursive_lock_destroy(self.rawLock)
    self.rawLock.deallocate()
  }

  @inline(__always)
  func lock() {
    mhkv_recursive_lock_lock(self.rawLock)
  }

  @inline(__always)
  func unlock() {
    mhkv_recursive_lock_unlock(self.rawLock)
  }

  @inline(__always)
  func tryLock() -> Bool {
    mhkv_recursive_lock_trylock(self.rawLock)
  }

  @inline(__always)
  func withLock<R, E: Error>(_ body: () throws(E) -> R) throws(E) -> R {
    self.lock()
    defer { self.unlock() }
    return try body()
  }
}
