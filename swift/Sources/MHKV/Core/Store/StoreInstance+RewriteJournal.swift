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

// Keeping a store whose process stops while its file is being rewritten. The C++ core has nothing
// like it.
//
// A full write-back moves the records about in place. Until it is done and the metadata describes
// the result, the file matches neither its checksum nor its last confirmed one, so a process that
// stops part way leaves a store that fails its integrity check, and every key is discarded.
//
// Before a rewrite touches the data, the library copies the metadata and the data to a journal
// beside the store, `<store>.journal`. The journal and its directory entry reach disk before
// the metadata marks it active. The data and then the new metadata reach disk before a final
// sequence change retires the journal. A load that finds a journal with the metadata's
// sequence number knows the rewrite did not end, and puts the journal's metadata and data back.
// Either way the store is what it was before the rewrite or what the rewrite made it.
//
// The journal is the metadata file's 112 bytes, the size of the data file's contents that
// follow, and those contents: the size header and the data. Creating, opening, or emptying a file
// each costs several times what a small rewrite does, so the journal is left open and in place
// between rewrites: once the metadata's sequence number has moved on, it means nothing.
//
// Neither of the store's files changes format, and a store is never left needing its journal by a
// rewrite that ended: the C++ core, which ignores the journal, reads the same files it always has.

extension StoreState {
  // MARK: - Writing the journal

  struct RewriteJournal {
    let original: MetaInfo
    let size: Int
  }

  /// Copies the metadata and the data, as they are before a rewrite, to the journal.
  ///
  /// The journal gets the next sequence number. Publish that number in the metadata only
  /// once the entire journal is durable. A failed preparation must stop the rewrite.
  mutating func beginRewriteJournal() -> RewriteJournal? {
    guard !self.isReadOnly, self.metaFile.isFileValid,
      let data = self.file.memory, let meta = self.metaFile.memory,
      self.actualSize <= self.file.size - fixed32Size,
      let length = UInt32(exactly: fixed32Size + self.actualSize)
    else { return nil }
    var original = MetaInfo(reading: meta)
    original.moveToSequence(original.sequence &+ 1)
    let opening = self.journalDescriptor < 0
    if opening {
      self.journalDescriptor = self.fileSystem.open(
        self.paths.journal,
        O_WRONLY | O_CREAT | O_CLOEXEC,
        S_IRWXU
      )
      self.giveJournalDataProtection()
    }
    let descriptor = self.journalDescriptor
    guard descriptor >= 0 else {
      Log.warning("[\(self.id)] cannot open the rewrite journal, errno: \(errno)")
      return nil
    }
    let dataSize = fixed32Size + self.actualSize
    let didWrite: Bool
    if dataSize <= Self.coalescedJournalWriteLimit {
      let totalSize = Self.journalHeaderSize + dataSize
      didWrite = withUnsafeTemporaryAllocation(byteCount: totalSize, alignment: 8) { buffer in
        let base = buffer.baseAddress!
        original.write(to: base)
        buffer.storeBytes(
          of: length.littleEndian,
          toByteOffset: MetaInfo.size,
          as: UInt32.self
        )
        (base + Self.journalHeaderSize).copyMemory(from: data, byteCount: dataSize)
        return self.fileSystem.lseek(descriptor, 0, SEEK_SET) == 0
          && self.fileSystem.writeAll(descriptor, UnsafeRawBufferPointer(buffer))
      }
    } else {
      didWrite = withUnsafeTemporaryAllocation(
        byteCount: Self.journalHeaderSize,
        alignment: 8
      ) { header in
        original.write(to: header.baseAddress!)
        header.storeBytes(
          of: length.littleEndian,
          toByteOffset: MetaInfo.size,
          as: UInt32.self
        )
        return self.fileSystem.lseek(descriptor, 0, SEEK_SET) == 0
          && self.fileSystem.writeAll(descriptor, UnsafeRawBufferPointer(header))
          && self.fileSystem.writeAll(
            descriptor,
            UnsafeRawBufferPointer(start: data, count: dataSize)
          )
      }
    }
    guard didWrite, self.fileSystem.flushToDrive(descriptor) == 0,
      !opening || self.fileSystem.syncDirectory(self.paths.directory)
    else {
      Log.warning("[\(self.id)] cannot write the rewrite journal, errno: \(errno)")
      // What was written of it must not be taken for a journal.
      _ = self.fileSystem.ftruncate(descriptor, 0)
      self.closeRewriteJournal()
      return nil
    }
    self.metaInfo.moveToSequence(original.sequence)
    self.metaInfo.writeSequence(to: meta)
    self.metaFile.didChange(0..<MetaInfo.size)
    guard self.metaFile.syncToDrive() else { return nil }
    return RewriteJournal(original: original, size: Self.journalHeaderSize + dataSize)
  }

  /// The caller has flushed the data and written metadata with the journal still active.
  /// Keep the journal until both the metadata and its final sequence change have flushed.
  mutating func commitRewrite() -> Bool {
    guard self.metaFile.syncToDrive(), let meta = self.metaFile.memory else { return false }
    self.metaInfo.moveToSequence(self.metaInfo.sequence &+ 1)
    self.metaInfo.writeSequence(to: meta)
    self.metaFile.didChange(0..<MetaInfo.size)
    return self.metaFile.syncToDrive()
  }

  /// On a reported failure keep the old key and flags usable. The next load recovers the
  /// data under the active sequence, even when the new checksum had already been written.
  mutating func finishRewrite(_ journal: RewriteJournal) -> Bool {
    guard self.commitRewrite() else {
      journal.original.write(to: self.metaFile.memory!)
      self.metaFile.didChange(0..<MetaInfo.size)
      self.writeBackChanges()
      self.invalidateLoad()
      return false
    }
    self.endRewriteJournal(size: journal.size)
    return true
  }

  /// Called once a rewrite has ended and the metadata's sequence number has moved on from its
  /// journal's. A large journal is emptied, so that a store does not take twice its size on disk.
  private func endRewriteJournal(size: Int) {
    if size > Self.largestJournalKept {
      _ = self.fileSystem.ftruncate(self.journalDescriptor, 0)
    }
  }

  /// Closes the journal's descriptor, which the next rewrite opens again.
  /// Gives the journal the data file's data protection class, as it holds a copy of that file.
  /// A new file otherwise takes its directory's class, and one stricter than the data file's
  /// could not be written while the device is locked.
  private func giveJournalDataProtection() {
    #if canImport(Darwin)
      guard self.journalDescriptor >= 0 else { return }
      let dataDescriptor = open(self.paths.data, O_RDONLY | O_CLOEXEC)
      guard dataDescriptor >= 0 else { return }
      defer { close(dataDescriptor) }
      let protectionClass = fcntl(dataDescriptor, F_GETPROTECTIONCLASS)
      if protectionClass > 0, fcntl(self.journalDescriptor, F_GETPROTECTIONCLASS) != protectionClass
      {
        _ = fcntl(self.journalDescriptor, F_SETPROTECTIONCLASS, protectionClass)
      }
    #endif
  }

  mutating func closeRewriteJournal() {
    if self.journalDescriptor >= 0 {
      _ = self.fileSystem.close(self.journalDescriptor)
      self.journalDescriptor = -1
    }
  }

  private static var largestJournalKept: Int { 1 << 18 }

  /// Small journals combine header and data into one write syscall.
  private static var coalescedJournalWriteLimit: Int { 8_192 }

  /// The metadata, then the size of what follows.
  private static var journalHeaderSize: Int { MetaInfo.size + fixed32Size }

  // MARK: - Recovering from it

  enum RewriteRecovery {
    case unnecessary
    case recovered
    case failed
  }

  /// Called with the exclusive lock held and both files mapped. On success, the in-memory
  /// metadata matches the recovered file. On failure, the caller must stop before applying
  /// the corruption policy to data that the journal may still recover.
  mutating func recoverInterruptedRewrite() -> RewriteRecovery {
    guard let journal = self.readJournal(), let meta = self.metaFile.memory else { return .failed }
    var journalMeta = MetaInfo()
    var dataSize = 0
    var isWhole = false
    journal.withUnsafeBytes { journal in
      guard journal.count >= Self.journalHeaderSize + fixed32Size else { return }
      journalMeta = MetaInfo(reading: journal.baseAddress!)
      dataSize = storedSize(
        UInt32(littleEndian: journal.loadUnaligned(fromByteOffset: MetaInfo.size, as: UInt32.self))
      )
      guard dataSize >= fixed32Size, journal.count >= Self.journalHeaderSize + dataSize else {
        return
      }
      let records = journal[Self.journalHeaderSize..<(Self.journalHeaderSize + dataSize)]
        .dropFirst(fixed32Size)
      isWhole =
        CRC32.checksum(0, UnsafeRawBufferPointer(rebasing: records)) == journalMeta.crcDigest
    }
    // A journal that was not written whole was not followed by a rewrite, and one with another
    // sequence number is left over from a rewrite that ended.
    guard isWhole, journalMeta.sequence == self.metaInfo.sequence else { return .unnecessary }

    // The rewrite's last writes are the size, the checksum, and then the sequence number. If the
    // size and checksum match the data, everything but the sequence number was written.
    let size = self.readActualSize()
    if size + fixed32Size <= self.file.size, let data = self.file.memory,
      CRC32.checksum(0, UnsafeRawBufferPointer(start: data + fixed32Size, count: size))
        == self.metaInfo.crcDigest
    {
      guard self.file.syncToDrive(), self.commitRewrite() else { return .failed }
      return .recovered
    }

    Log.warning("[\(self.id)] a rewrite was interrupted, restoring \(dataSize) bytes")
    if self.file.size < dataSize {
      guard self.file.truncate(to: dataSize) else { return .failed }
    }
    guard let data = self.file.memory else { return .failed }
    journal.withUnsafeBytes {
      data.copyMemory(from: $0.baseAddress! + Self.journalHeaderSize, byteCount: dataSize)
    }
    self.file.didChange(0..<dataSize)
    guard self.file.syncToDrive() else { return .failed }
    journalMeta.write(to: meta)
    self.metaFile.didChange(0..<MetaInfo.size)
    self.metaInfo = journalMeta
    guard self.commitRewrite() else { return .failed }
    return .recovered
  }

  private func readJournal() -> [UInt8]? {
    let descriptor = self.fileSystem.open(self.paths.journal, O_RDONLY | O_CLOEXEC, 0)
    guard descriptor >= 0 else { return nil }
    defer { _ = self.fileSystem.close(descriptor) }
    guard let size = self.fileSystem.fileSize(descriptor) else { return nil }
    var bytes = [UInt8](repeating: 0, count: size)
    var count = 0
    while count < size {
      let read = bytes.withUnsafeMutableBytes {
        self.fileSystem.read(descriptor, $0.baseAddress! + count, size - count)
      }
      if read < 0 && errno == EINTR {
        continue
      }
      // A short file read in full can be an unfinished journal. A short read of a larger
      // file leaves us unable to decide whether that journal is needed.
      guard read > 0 else { return nil }
      count += read
    }
    return bytes
  }
}
