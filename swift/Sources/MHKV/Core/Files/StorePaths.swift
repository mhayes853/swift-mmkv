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

/// Where MMKV keeps a store's files, from `encodeFilePath`, `mappedKVPathWithID`,
/// `crcPathWithPath`, `mmapedKVKey`, and `NameSpace` in MMKV.cpp.
struct StorePaths: Sendable {
  let root: String
  let relativePath: String
  let data: String
  let meta: String
  let journal: String

  /// A listed path is already encoded. In particular, a hash cannot be turned back into an ID.
  init(relativePath: String, root: String) {
    self.root = root
    self.relativePath = relativePath
    self.data = "\(root)/\(relativePath)"
    self.meta = Self.metaPath(dataPath: self.data)
    self.journal = self.data + ".journal"
  }

  init(id: String, root: String) {
    self.init(relativePath: Self.relativeDataPath(id: id, root: root).path, root: root)
  }

  var isHashed: Bool { self.relativePath.contains("/") }

  var directory: String {
    self.isHashed ? Self.hashedDirectory(in: self.root) : self.root
  }

  var isComplete: Bool {
    access(self.data, F_OK) == 0 && access(self.meta, F_OK) == 0
  }

  static func hashedDirectory(in root: String) -> String {
    "\(root)/\(Self.specialCharacterDirectoryName)"
  }

  /// All names to check for an already open store, without migrating anything.
  static func candidates(id: String, root: String) -> [Self] {
    let current = Self(id: id, root: root)
    #if os(Android)
      return [current, Self(id: Self.instanceKey(id: id, root: root), root: root)]
    #else
      return [current]
    #endif
  }

  /// Resolve once, before opening the files. On Android use the old name if the move is blocked.
  static func resolve(id: String, root: String) -> Self? {
    let paths = Self(id: id, root: root)
    guard paths.isUnambiguous else { return nil }
    #if os(Android)
      let legacy = Self(id: Self.instanceKey(id: id, root: root), root: root)
      if legacy.data != paths.data, legacy.isComplete, access(paths.data, F_OK) != 0 {
        guard errno == ENOENT, legacy.isUnambiguous else { return nil }
        return legacy.migrate(to: paths)
      }
    #endif
    return paths
  }

  // MARK: - Identifier encoding and conflicts

  /// The directory, inside the root, for stores whose identifiers contain special characters.
  static let specialCharacterDirectoryName = "specialCharacter"

  /// The characters that send a store to the special character directory under the MD5 of its
  /// identifier. MMKV tests each byte with `strchr`, which also matches a NUL byte.
  private static let specialCharacters = Set("\\/:*?\"<>|".utf8).union([0])

  static func reservedSuffix(_ name: String) -> String? {
    let lower = name.lowercased()
    if lower.hasSuffix(".crc") { return ".crc" }
    if lower.hasSuffix(".journal") { return ".journal" }
    return nil
  }

  /// New identifiers that could name another store's metadata or journal use the existing
  /// hashed layout, even on a case-sensitive volume. Preserve an older plain name only
  /// when it has its own metadata. The sidecar alone belongs to the other store.
  static func relativeDataPath(id: String, root: String? = nil) -> (path: String, isSpecial: Bool) {
    if !id.utf8.contains(where: Self.specialCharacters.contains) {
      if Self.reservedSuffix(id) == nil { return (id, false) }
      if let root {
        // A lookup failure must not silently open an empty hashed store over a legacy ID.
        if access("\(root)/\(id).crc", F_OK) == 0 || (errno != ENOENT && errno != ENAMETOOLONG) {
          return (id, false)
        }
      }
    }
    return ("\(Self.specialCharacterDirectoryName)/\(Self.md5Hex(id))", true)
  }

  /// A legacy store named e.g. notes.crc has its own notes.crc.crc. Refuse to mutate
  /// either store when the same file could serve two purposes. Never guess on I/O errors.
  var isUnambiguous: Bool {
    let path = self.data
    func missing(_ path: String) -> Bool {
      access(path, F_OK) != 0 && (errno == ENOENT || errno == ENAMETOOLONG)
    }
    guard missing(path + ".crc.crc"), missing(path + ".journal.crc") else { return false }
    guard let suffix = Self.reservedSuffix(path) else { return true }
    let parent = String(path.dropLast(suffix.count))
    return self.isComplete
      && missing(parent) && missing(parent + (suffix == ".crc" ? ".journal" : ".crc"))
  }

  /// The path of a store's metadata file.
  static func metaPath(dataPath: String) -> String {
    dataPath + ".crc"
  }

  // MARK: - Registry keys and root normalization

  /// The key MMKV registers an instance under, so that every open of the same files in a process
  /// shares one instance.
  static func instanceKey(id: String, root: String) -> String {
    Self.md5Hex("\(root)/\(id)")
  }

  /// The lowercase hexadecimal MD5 digest of a string's UTF-8 bytes.
  static func md5Hex(_ string: String) -> String {
    var digest = [UInt8](repeating: 0, count: 16)
    var string = string
    string.withUTF8 { mhkv_md5_digest($0.baseAddress, $0.count, &digest) }
    let digits = Array("0123456789abcdef".utf8)
    var hex = [UInt8]()
    hex.reserveCapacity(32)
    for byte in digest {
      hex.append(digits[Int(byte >> 4)])
      hex.append(digits[Int(byte & 0xf)])
    }
    return String(decoding: hex, as: UTF8.self)
  }

  /// A root directory as MMKV's `NameSpace` records it: absolute, with symbolic links in the part
  /// that exists resolved (`std::filesystem::weakly_canonical`), and without a trailing slash.
  static func normalizedRoot(_ root: String) -> String {
    Self.weaklyCanonical(Self.absolute(root))
  }

  private static func absolute(_ path: String) -> String {
    if path.hasPrefix("/") {
      return path
    }
    guard let buffer = getcwd(nil, 0) else { return path }
    defer { free(buffer) }
    let cwd = String(cString: buffer)
    return cwd.hasSuffix("/") ? cwd + path : cwd + "/" + path
  }

  /// `weakly_canonical`: the longest prefix that exists made canonical, the rest appended, and the
  /// whole normalized lexically. A trailing slash is dropped, which ``normalizedRoot(_:)`` does
  /// anyway.
  private static func weaklyCanonical(_ path: String) -> String {
    let components = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    var existing = components.count
    var canonical: String?
    while existing >= 0 {
      let prefix = "/" + components.prefix(existing).joined(separator: "/")
      if let resolved = Self.realPath(prefix) {
        canonical = resolved
        break
      }
      existing -= 1
    }
    var result = (canonical ?? "/").split(separator: "/").map(String.init)
    for component in components.dropFirst(max(existing, 0)) {
      switch component {
      case ".": continue
      case "..": if !result.isEmpty { result.removeLast() }
      default: result.append(component)
      }
    }
    return "/" + result.joined(separator: "/")
  }

  private static func realPath(_ path: String) -> String? {
    guard let resolved = realpath(path, nil) else { return nil }
    defer { free(resolved) }
    return String(cString: resolved)
  }
}

#if os(Android)
  extension StorePaths {
    /// Older Android versions named stores after a hash of their path. MMKV_Android.cpp
    /// checks the data file here, though open stores hold the range on their metadata.
    fileprivate func migrate(to target: Self) -> Self? {
      let descriptor = open(self.data, O_CLOEXEC | O_RDWR)
      guard descriptor >= 0 else { return self }
      defer { close(descriptor) }
      let lock = FileLock(descriptor: descriptor, kind: .openFileDescription(start: 2, length: 3))
      guard lock.tryLock(.exclusive).locked else { return self }
      defer { lock.unlock(.exclusive) }
      guard makeDirectories(target.directory), rename(self.data, target.data) == 0 else {
        return self
      }
      guard rename(self.meta, target.meta) == 0 else {
        return rename(target.data, self.data) == 0 ? self : nil
      }
      return target
    }
  }
#endif
