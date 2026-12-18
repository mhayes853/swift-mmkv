import CSwiftMMKVCrypto

#if Logging
  import Logging
#endif

/// The library's log messages, backing ``MMKVLog``.
///
/// A message goes to the handler if one is set, otherwise to swift-log when the `Logging` trait
/// is enabled, and otherwise to standard error, or on Android to the system log. Messages below
/// ``minimumLevel`` are not formed at all.
enum Log {
  typealias Handler = @Sendable (MMKVLog.Message) -> Void

  private struct Destination {
    var handler: Handler?
    #if Logging
      var logger: Logger?

      /// The logger is made when it is first needed, so that it is made by whatever logging
      /// system the app has bootstrapped by then.
      mutating func resolveLogger() -> Logger {
        if let logger = self.logger { return logger }
        let logger = Logger(label: "swift-mmkv")
        self.logger = logger
        return logger
      }
    #endif
  }

  /// What ``minimumLevel`` is stored as when nothing is logged.
  private static let noLevel: Int64 = 4

  nonisolated(unsafe) private static let minimum: UnsafeMutablePointer<Int64> = {
    let pointer = UnsafeMutablePointer<Int64>.allocate(capacity: 1)
    pointer.initialize(to: Int64(MMKVLog.Level.warning.rawValue))
    return pointer
  }()

  private static let destination = Lock(Destination())

  /// The least severe level that is logged, which starts as ``MMKVLog/Level/warning``, or `nil`
  /// to log nothing.
  static var minimumLevel: MMKVLog.Level? {
    get { MMKVLog.Level(rawValue: Int(swiftmmkv_atomic_load(Self.minimum))) }
    set {
      swiftmmkv_atomic_store(Self.minimum, newValue.map { Int64($0.rawValue) } ?? Self.noLevel)
    }
  }

  static func setHandler(_ handler: Handler?) {
    Self.destination.withLock { $0.handler = handler }
  }

  #if Logging
    static var logger: Logger {
      get { Self.destination.withLock { $0.resolveLogger() } }
      set { Self.destination.withLock { $0.logger = newValue } }
    }
  #endif

  @inline(__always)
  static func info(
    _ message: @autoclosure () -> String,
    file: StaticString = #fileID,
    function: StaticString = #function,
    line: UInt = #line
  ) {
    Self.log(.info, message(), file: file, function: function, line: line)
  }

  @inline(__always)
  static func warning(
    _ message: @autoclosure () -> String,
    file: StaticString = #fileID,
    function: StaticString = #function,
    line: UInt = #line
  ) {
    Self.log(.warning, message(), file: file, function: function, line: line)
  }

  @inline(__always)
  static func error(
    _ message: @autoclosure () -> String,
    file: StaticString = #fileID,
    function: StaticString = #function,
    line: UInt = #line
  ) {
    Self.log(.error, message(), file: file, function: function, line: line)
  }

  @inline(__always)
  private static func log(
    _ level: MMKVLog.Level,
    _ message: @autoclosure () -> String,
    file: StaticString,
    function: StaticString,
    line: UInt
  ) {
    guard Int64(level.rawValue) >= swiftmmkv_atomic_load(Self.minimum) else { return }
    Self.emit(level, message(), file: file, function: function, line: line)
  }

  @inline(never)
  private static func emit(
    _ level: MMKVLog.Level,
    _ message: String,
    file: StaticString,
    function: StaticString,
    line: UInt
  ) {
    #if Logging
      let (handler, logger) = Self.destination.withLock { destination in
        (destination.handler, destination.handler == nil ? destination.resolveLogger() : nil)
      }
      if let handler {
        handler(
          MMKVLog.Message(
            level: level,
            text: message,
            file: "\(file)",
            function: "\(function)",
            line: Int(line)
          )
        )
        return
      }
      if let logger {
        logger.log(
          level: Logger.Level(level),
          "\(message)",
          source: "MMKV",
          file: "\(file)",
          function: "\(function)",
          line: line
        )
        return
      }
    #else
      if let handler = Self.destination.withLock({ $0.handler }) {
        handler(
          MMKVLog.Message(
            level: level,
            text: message,
            file: "\(file)",
            function: "\(function)",
            line: Int(line)
          )
        )
        return
      }
    #endif
    "\(function)".withCString { function in
      message.withCString { swiftmmkv_log_write(Int32(level.rawValue), function, $0) }
    }
  }
}
