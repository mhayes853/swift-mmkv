/// One open instance of a store, and the state shared by every ``MMKVStore`` over it.
///
/// The public types hold one of these privately, so that none of them needs a member that is
/// visible to the rest of the module. Every operation goes to ``engine``, the C++ core or the
/// Swift core that is replacing it, through the store's suspension gate. Which writes listeners
/// are told about is left to ``MMKVStore``, which names them to ``operationDidFinish(writingTo:)``.
///
/// It is a class so that a value reader or writer can refer to it without copying the engine.
final class MMKVCore: Sendable {
  let engine: EngineHandle
  let state: MMKVStoreState
  private let defaultExpiry: MMKVExpiry

  /// Opens the instance described by `configuration`, creating its files if they do not exist.
  init(_ configuration: MMKVConfiguration) throws(MMKVError) {
    if let encryption = configuration.encryption, !encryption.isValid {
      throw MMKVErrors.invalidEncryptionKey
    }
    LogSink.prepare()
    let opened = try MMKVStorage(path: configuration.directory.path)
      .opening(id: configuration.id) { () throws(MMKVError) -> EngineHandle in
        switch configuration.engine {
        case .cxx: .cxx(try CxxEngine(configuration))
        case .swift: .swift(try SwiftEngine(configuration))
        }
      } state: {
        MMKVStoreState.shared(
          for: $0,
          id: configuration.id,
          isMultiProcess: configuration.mode == .multiProcess,
          externalChanges: configuration.externalChanges
        )
      }
    if !configuration.isReadOnly, let protectionClass = configuration.fileProtection.cValue {
      let failures = MMKVStorage(path: configuration.directory.path)
        .setProtectionClass(protectionClass, forID: configuration.id)
      for (path, error) in failures {
        LogSink.log(.warning, "failed to set the file protection of [\(path)], errno \(error)")
      }
    }
    self.engine = opened.engine
    self.defaultExpiry = configuration.defaultExpiry
    self.state = opened.state
  }

  /// Runs an operation on the store's instance, unless the store is suspended or closed.
  ///
  /// - Returns: `nil`, without running `body`, if the store is suspended or closed.
  @inline(__always)
  private func perform<R, E: Error>(
    _ body: (EngineHandle) throws(E) -> R
  ) throws(E) -> R? {
    guard let pass = self.state.gate.enter() else { return nil }
    defer { self.state.gate.leave(pass) }
    return try body(self.engine)
  }

  /// As ``perform(_:)``, for a `body` that runs the caller's code.
  @inline(__always)
  private func performScope<R, E: Error>(
    _ body: (EngineHandle) throws(E) -> R
  ) throws(E) -> R? {
    guard self.state.gate.enterScope() else { return nil }
    defer { self.state.gate.leaveScope() }
    return try body(self.engine)
  }

  /// Runs a read on the store's instance.
  ///
  /// - Returns: The result of `body`, or `nil`, as for a key with no value, if the store is
  ///   suspended or closed.
  @inline(__always)
  func read<R, E: Error>(_ body: (EngineHandle) throws(E) -> R?) throws(E) -> R? {
    try self.perform(body) ?? nil
  }

  /// As ``read(_:)``, for a `body` that runs the caller's code.
  @inline(__always)
  func readScope<R, E: Error>(_ body: (EngineHandle) throws(E) -> R?) throws(E) -> R? {
    try self.performScope(body) ?? nil
  }

  /// Runs a write on the store's instance.
  ///
  /// - Returns: The result of `body`, or `false` if the store is suspended or closed.
  @inline(__always)
  func write(_ body: (EngineHandle) -> Bool) -> Bool {
    self.perform(body) ?? false
  }

  /// Tells listeners about anything the engine noticed while it held its locks, and then about
  /// the write to `key` if the operation made one. Called once an operation has returned.
  @inline(__always)
  func operationDidFinish(writingTo key: String? = nil) {
    self.state.deliverChanges(afterWritingTo: key)
  }
}

// MARK: - Keys

extension MMKVCore {
  var count: Int {
    self.perform { $0.count } ?? 0
  }

  var keys: Set<String> {
    self.perform { $0.keys } ?? []
  }

  func contains(_ key: String) -> Bool {
    self.perform { $0.contains(key) } ?? false
  }

  func remove(_ key: String) -> Bool {
    self.write { $0.remove(key) }
  }

  func remove(_ keys: [String]) {
    guard !keys.isEmpty else { return }
    self.perform { $0.remove(keys) }
  }

  func removeAll(keepingCapacity: Bool) {
    if self.perform({ $0.removeAll(keepingCapacity: keepingCapacity) }) != nil {
      self.state.markLocalFileWrite()
    }
  }
}

// MARK: - Import

extension MMKVCore {
  func importAll(from source: MMKVCore) -> Int {
    let count =
      self.perform { engine in
        source.perform { engine.importAll(from: $0) } ?? 0
      } ?? 0
    if count > 0 {
      self.state.markLocalFileWrite()
    }
    return count
  }
}

// MARK: - Suspension

extension MMKVCore {
  var isSuspended: Bool {
    self.state.gate.isSuspended
  }

  func suspend() {
    guard self.state.canSuspend else { return }
    self.state.externalChanges?.setSuspended(true)
    self.state.gate.suspend()
  }

  func resume() -> Bool {
    guard self.state.gate.resume() else { return false }
    if let coordinator = self.state.externalChanges {
      if self.state.hasListeners {
        // Load the file if it was subscribed while suspended, and catch up its metadata and
        // fingerprints so the coordinator does not emit a duplicate batch after `.resumed`.
        self.checkContentChanged()
        self.state.discardPendingExternalChanges()
      }
      coordinator.setSuspended(false)
    }
    return true
  }
}

// MARK: - Closing

extension MMKVCore {
  var isClosed: Bool {
    self.state.gate.isClosed
  }

  /// Turns every operation away for good, and closes the instance once nothing is using it.
  /// Every ``MMKVCore`` over the instance holds its engine, and none uses it again.
  ///
  /// - Returns: Whether this call closed the store, rather than finding it closed.
  func close() -> Bool {
    let engine = self.engine
    self.state.externalChanges?.close()
    return self.state.gate.close { MMKVStorage.close(engine) }
  }
}

// MARK: - Locking and maintenance

extension MMKVCore {
  /// Runs `body` with the instance's recursive lock held.
  ///
  /// Listeners are not told about a change while the lock is held: about an external one because
  /// a listener that waits on another thread would deadlock against it, and about a key so that
  /// they never see part of what `body` writes. They are told once the outermost call releases
  /// the lock.
  ///
  /// While the store is suspended, and once it is closed, `body` runs without the lock, and
  /// every operation in it is turned away.
  func withLock<R, E: Error>(_ body: () throws(E) -> R) throws(E) -> R {
    guard self.lockExclusive(isHeldAcrossCalls: false) else { return try body() }
    defer { self.unlockExclusive(isHeldAcrossCalls: false) }
    return try body()
  }

  /// Takes the lock as ``withLock(_:)`` does, until a matching
  /// ``unlockExclusive(isHeldAcrossCalls:)`` on the same thread.
  ///
  /// - Parameter isHeldAcrossCalls: Whether the unlock is a later call of the caller's, and not
  ///   the end of a body. Only such a lock can be given up by an unlock that is one too.
  /// - Returns: Whether the lock was taken. It is not while the store is suspended, and once it
  ///   is closed.
  func lockExclusive(isHeldAcrossCalls: Bool = true) -> Bool {
    guard self.state.gate.enterScope(isHeldAcrossCalls: isHeldAcrossCalls) else { return false }
    self.engine.lock()
    self.state.beginDeferringChanges()
    return true
  }

  /// Gives up what a ``lockExclusive(isHeldAcrossCalls:)`` with the same argument took on the
  /// calling thread.
  ///
  /// - Returns: Whether there was anything to give up. A thread that holds no lock across calls
  ///   has none: it took nothing, or took it on another thread.
  @discardableResult
  func unlockExclusive(isHeldAcrossCalls: Bool = true) -> Bool {
    guard !isHeldAcrossCalls || self.state.gate.isInScopeHeldAcrossCalls else { return false }
    self.state.endDeferringChanges()
    self.engine.unlock()
    self.state.gate.leaveScope(isHeldAcrossCalls: isHeldAcrossCalls)
    self.state.deliverChanges()
    return true
  }

  var totalSize: Int {
    self.perform { $0.totalSize } ?? 0
  }

  var actualSize: Int {
    self.perform { $0.actualSize } ?? 0
  }

  func checkContentChanged() {
    self.perform { $0.checkContentChanged() }
  }

  /// Adds `listener`, after starting to report which keys another process changes, which a
  /// store does once something listens to it.
  func subscribe(_ listener: @escaping MMKVStoreState.Listener) -> MMKVSubscription {
    self.trackChangedKeys()
    return self.state.subscribe(listener)
  }

  /// Starts reporting which keys another process changes. A suspended store starts at its next
  /// operation once it is resumed.
  ///
  /// Loading the store can notice another process's changes, which the listeners it already has
  /// are told about straight away.
  private func trackChangedKeys() {
    guard self.perform({ $0.trackChangedKeys(loading: true) }) == nil else {
      self.operationDidFinish()
      return
    }
    guard !self.isClosed else { return }
    self.engine.trackChangedKeys(loading: false)
  }

  func trim() {
    self.perform { $0.trim() }
  }

  func clearMemoryCache() {
    self.perform { $0.clearMemoryCache() }
  }

  func sync() {
    self.perform { $0.sync() }
    self.state.externalChanges?.flushPendingPost()
  }

  /// The number of seconds the core should keep a key written now with `expiry` for, or zero
  /// for good. A write that names no expiry has the one this store was opened with.
  func expirySeconds(for expiry: MMKVExpiry?) -> UInt32 {
    SwiftMMKV.expirySeconds(for: expiry ?? self.defaultExpiry)
  }

  /// Whether the store's file records when each key expires.
  var isExpiryEnabled: Bool {
    self.perform { engine in
      // Another process may have changed the file's format since it was last read.
      engine.checkContentChanged()
      return engine.isExpiryEnabled
    } ?? false
  }

  func disableExpiry() throws(MMKVError) {
    let didDisable = self.perform { engine in
      engine.lock()
      defer { engine.unlock() }
      // The engine keeps every key it holds, and it holds an expired key until it is asked to
      // look for them, which counting the keys does.
      _ = engine.count
      return engine.disableExpiry()
    }
    guard let didDisable else { throw MMKVErrors.unavailable(self.state) }
    guard didDisable else { throw MMKVErrors.disableExpiryFailed }
    self.state.markLocalFileWrite()
  }

  func rekey(_ encryption: MMKVConfiguration.Encryption?) throws(MMKVError) {
    if let encryption, !encryption.isValid {
      throw MMKVErrors.invalidEncryptionKey
    }
    guard let didRekey = self.perform({ $0.rekey(encryption) }) else {
      throw MMKVErrors.unavailable(self.state)
    }
    guard didRekey else { throw MMKVErrors.rekeyFailed }
    self.state.markLocalFileWrite()
  }
}

extension MMKVConfiguration.FileProtection {
  /// The number Darwin gives the class, or `nil` to leave a file's class alone.
  fileprivate var cValue: Int32? {
    switch self {
    case .completeUntilFirstUserAuthentication: 3
    case .none: 4
    case .unchanged: nil
    }
  }
}
