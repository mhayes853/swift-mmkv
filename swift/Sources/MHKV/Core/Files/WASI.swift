#if os(WASI)
  import CMHKVCrypto
  import WASILibc

  // What the library uses of a POSIX C library that wasi-libc lacks, or declares in a way Swift
  // cannot import.

  // MARK: - Files

  let O_CREAT = mhkv_o_creat
  let O_DIRECTORY = mhkv_o_directory
  let O_EXCL = mhkv_o_excl
  let O_CLOEXEC = mhkv_o_cloexec
  let S_IFREG = mhkv_s_ifreg

  /// Creates and opens a file with a name no other file has, replacing the `X`s that `template`
  /// ends in.
  func mkstemp(_ template: UnsafeMutablePointer<CChar>) -> Int32 {
    let characters = Array("abcdefghijklmnopqrstuvwxyz0123456789".utf8)
    let end = Int(strlen(template))
    var start = end
    while start > 0, template[start - 1] == CChar(UInt8(ascii: "X")) { start -= 1 }
    for _ in 0..<100 {
      for index in start..<end { template[index] = CChar(characters.randomElement()!) }
      let descriptor = open(template, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, S_IRUSR | S_IWUSR)
      if descriptor >= 0 || errno != EEXIST { return descriptor }
    }
    return -1
  }

  // MARK: - File locks

  let LOCK_SH: Int32 = 1
  let LOCK_EX: Int32 = 2
  let LOCK_NB: Int32 = 4
  let LOCK_UN: Int32 = 8

  /// WASI has no file locks. No store can be opened in multi-process mode there, so the only
  /// locks this pretends to take are those around backing up and restoring a closed store.
  func flock(_ descriptor: Int32, _ operation: Int32) -> Int32 { 0 }

  // MARK: - Mappings

  let PROT_READ: Int32 = 1
  let PROT_WRITE: Int32 = 2
  let MAP_SHARED: Int32 = 1
  let MS_ASYNC: Int32 = 1
  let MS_SYNC: Int32 = 4

  /// WASI cannot map a file, so this copies it into memory. ``MemoryFile`` writes back what
  /// changes in the copy.
  func mmap(
    _ hint: UnsafeMutableRawPointer?,
    _ size: Int,
    _ protection: Int32,
    _ flags: Int32,
    _ descriptor: Int32,
    _ offset: off_t
  ) -> UnsafeMutableRawPointer? {
    let failed = UnsafeMutableRawPointer(bitPattern: -1)
    guard let address = malloc(size) else { return failed }
    var count = 0
    while count < size {
      let read = pread(descriptor, address + count, size - count, offset + off_t(count))
      if read < 0 && errno == EINTR { continue }
      guard read >= 0 else {
        free(address)
        return failed
      }
      if read == 0 { break }
      count += read
    }
    // A mapping reads as zeros past the end of its file.
    memset(address + count, 0, size - count)
    return address
  }

  func munmap(_ address: UnsafeMutableRawPointer, _ size: Int) -> Int32 {
    free(address)
    return 0
  }

  /// ``MemoryFile`` has already written the copy back by the time it calls this.
  func msync(_ address: UnsafeMutableRawPointer, _ size: Int, _ flags: Int32) -> Int32 { 0 }

  // MARK: - Clocks

  enum Clock {
    case monotonic
    case realtime
  }
  let CLOCK_MONOTONIC = Clock.monotonic
  let CLOCK_REALTIME = Clock.realtime

  @discardableResult
  func clock_gettime(_ clock: Clock, _ time: UnsafeMutablePointer<timespec>) -> Int32 {
    switch clock {
    case .monotonic: mhkv_clock_monotonic(time)
    case .realtime: mhkv_clock_realtime(time)
    }
  }

  @discardableResult
  func pthread_condattr_setclock(
    _ attributes: UnsafeMutablePointer<pthread_condattr_t>,
    _ clock: Clock
  ) -> Int32 {
    switch clock {
    case .monotonic: mhkv_condattr_set_monotonic(attributes)
    case .realtime: 0
    }
  }
#endif
