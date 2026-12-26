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

/// The system calls the library makes on files, gathered so that tests can make any of them
/// fail. ``live`` makes the real calls.
struct FileSystem: Sendable {
  var open: @Sendable (_ path: String, _ flags: Int32, _ mode: mode_t) -> Int32
  var close: @Sendable (_ descriptor: Int32) -> Int32
  var ftruncate: @Sendable (_ descriptor: Int32, _ size: off_t) -> Int32
  var lseek: @Sendable (_ descriptor: Int32, _ offset: off_t, _ whence: Int32) -> off_t
  var read:
    @Sendable (_ descriptor: Int32, _ buffer: UnsafeMutableRawPointer, _ count: Int) -> Int
  var write:
    @Sendable (_ descriptor: Int32, _ buffer: UnsafeRawPointer, _ count: Int) -> Int
  /// The size of an open file, or `nil` if it cannot be read.
  var fileSize: @Sendable (_ descriptor: Int32) -> Int?
  /// The size of a file by path, or `nil` if it cannot be read.
  var fileSizeAtPath: @Sendable (_ path: String) -> Int?
  var mmap:
    @Sendable (
      _ hint: UnsafeMutableRawPointer?, _ size: Int, _ protection: Int32, _ descriptor: Int32
    ) -> UnsafeMutableRawPointer?
  var munmap: @Sendable (_ address: UnsafeMutableRawPointer, _ size: Int) -> Int32
  var msync:
    @Sendable (_ address: UnsafeMutableRawPointer, _ size: Int, _ flags: Int32) -> Int32
  /// Flushes writes to a descriptor, including ordinary writes to the rewrite journal.
  var flushToDrive: @Sendable (_ descriptor: Int32) -> Int32
  var flock: @Sendable (_ descriptor: Int32, _ operation: Int32) -> Int32
  var unlink: @Sendable (_ path: String) -> Int32

  func syncDirectory(_ path: String) -> Bool {
    #if os(WASI)
      // WASI cannot flush a directory: hosts refuse to, or have nothing that corresponds to it.
      return true
    #else
      let fd = self.open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC, 0)
      guard fd >= 0 else { return false }
      defer { _ = self.close(fd) }
      return self.flushToDrive(fd) == 0
    #endif
  }

  func writeAll(_ descriptor: Int32, _ bytes: UnsafeRawBufferPointer) -> Bool {
    var written = 0
    while written < bytes.count {
      let count = self.write(
        descriptor,
        bytes.baseAddress! + written,
        bytes.count - written
      )
      if count < 0 && errno == EINTR {
        continue
      }
      guard count > 0 else { return false }
      written += count
    }
    return true
  }

  static let live = FileSystem(
    open: systemOpen,
    close: systemClose,
    ftruncate: systemFtruncate,
    lseek: systemLseek,
    read: systemRead,
    write: systemWrite,
    fileSize: { descriptor in
      var status = stat()
      return fstat(descriptor, &status) == 0 ? sizeOfFile(status) : nil
    },
    fileSizeAtPath: { path in
      var status = stat()
      return stat(path, &status) == 0 ? sizeOfFile(status) : nil
    },
    mmap: systemMmap,
    munmap: systemMunmap,
    msync: systemMsync,
    flushToDrive: { descriptor in
      #if canImport(Darwin)
        // Not every file system can do a full sync.
        if fcntl(descriptor, F_FULLFSYNC) == 0 { return 0 }
        guard errno == ENOTSUP || errno == EINVAL || errno == ENOTTY else { return -1 }
      #endif
      return fsync(descriptor)
    },
    flock: systemFlock,
    unlink: systemUnlink
  )
}

/// The size `status` gives, or `nil`, with `errno` set, if it does not fit in an `Int`.
private func sizeOfFile(_ status: stat) -> Int? {
  guard let size = Int(exactly: status.st_size) else {
    errno = EOVERFLOW
    return nil
  }
  return size
}

// At file scope these names refer to the C functions, not to the members above.
@Sendable private func systemOpen(_ path: String, _ flags: Int32, _ mode: mode_t) -> Int32 {
  open(path, flags, mode)
}
@Sendable private func systemClose(_ descriptor: Int32) -> Int32 { close(descriptor) }
@Sendable private func systemFtruncate(_ descriptor: Int32, _ size: off_t) -> Int32 {
  ftruncate(descriptor, size)
}
@Sendable private func systemLseek(_ descriptor: Int32, _ offset: off_t, _ whence: Int32) -> off_t {
  lseek(descriptor, offset, whence)
}
@Sendable private func systemRead(
  _ descriptor: Int32,
  _ buffer: UnsafeMutableRawPointer,
  _ count: Int
) -> Int {
  read(descriptor, buffer, count)
}
@Sendable private func systemWrite(_ descriptor: Int32, _ buffer: UnsafeRawPointer, _ count: Int)
  -> Int
{
  write(descriptor, buffer, count)
}
@Sendable private func systemMmap(
  _ hint: UnsafeMutableRawPointer?,
  _ size: Int,
  _ protection: Int32,
  _ descriptor: Int32
) -> UnsafeMutableRawPointer? {
  let address = mmap(hint, size, protection, MAP_SHARED, descriptor, 0)
  // MAP_FAILED, which not every C library exposes to Swift.
  return address == UnsafeMutableRawPointer(bitPattern: -1) ? nil : address
}
@Sendable private func systemMunmap(_ address: UnsafeMutableRawPointer, _ size: Int) -> Int32 {
  munmap(address, size)
}
@Sendable private func systemMsync(
  _ address: UnsafeMutableRawPointer,
  _ size: Int,
  _ flags: Int32
) -> Int32 {
  msync(address, size, flags)
}
@Sendable private func systemFlock(_ descriptor: Int32, _ operation: Int32) -> Int32 {
  flock(descriptor, operation)
}
@Sendable private func systemUnlink(_ path: String) -> Int32 { unlink(path) }

/// The memory page size, which MMKV calls `DEFAULT_MMAP_SIZE`: every file is a multiple of it.
let pageSize = Int(getpagesize())

/// Rounds `value` up to a multiple of `multiple`, or down to the largest one if that would
/// overflow.
func roundUp(_ value: Int, toMultipleOf multiple: Int) -> Int {
  (min(value, Int.max - (multiple - 1)) + (multiple - 1)) / multiple * multiple
}

/// What tells one file from every other, whatever path it is reached by.
struct FileIdentity: Hashable, Sendable {
  private let device: UInt64
  private let inode: UInt64

  /// The identity of the file at `path`, or `nil` if there is no file there.
  init?(path: String) {
    var status = stat()
    guard stat(path, &status) == 0 else { return nil }
    self.device = UInt64(truncatingIfNeeded: status.st_dev)
    self.inode = UInt64(truncatingIfNeeded: status.st_ino)
  }
}

func isRegularFile(atPath path: String) -> Bool {
  var status = stat()
  guard stat(path, &status) == 0 else { return false }
  return mode_t(status.st_mode) & mode_t(S_IFMT) == mode_t(S_IFREG)
}

/// The names of everything in the directory at `path`. A directory that does not exist has
/// nothing in it.
///
/// - Returns: `nil` if the directory exists but cannot be read.
func fileNames(inDirectoryAtPath path: String) -> [String]? {
  guard let stream = opendir(path) else {
    return errno == ENOENT ? [] : nil
  }
  defer { closedir(stream) }
  var names = [String]()
  while let entry = readdir(stream) {
    #if os(WASI)
      names.append(String(cString: mhkv_dirent_name(entry)))
    #else
      let name = withUnsafeBytes(of: entry.pointee.d_name) { bytes in
        String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
      }
      names.append(name)
    #endif
  }
  return names
}

/// Gives the file at `path` a data protection class, which Darwin numbers from 1 for the
/// strictest.
///
/// - Returns: The error number of the call that failed, or `nil` if the file has the class or
///   the platform has no data protection.
func setProtectionClass(_ protectionClass: Int32, ofFileAtPath path: String) -> Int32? {
  #if canImport(Darwin)
    let descriptor = open(path, O_RDWR | O_CLOEXEC)
    guard descriptor >= 0 else { return errno }
    defer { close(descriptor) }
    guard fcntl(descriptor, F_GETPROTECTIONCLASS) != protectionClass else { return nil }
    // The system turns a change away as busy for a moment after an earlier change to the same
    // file, which is over within a few hundred microseconds.
    for _ in 0..<50 {
      if fcntl(descriptor, F_SETPROTECTIONCLASS, protectionClass) == 0 { return nil }
      guard errno == EBUSY else { return errno }
      usleep(200)
    }
    return EBUSY
  #else
    return nil
  #endif
}
