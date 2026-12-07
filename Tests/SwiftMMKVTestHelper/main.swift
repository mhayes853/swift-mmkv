@_spi(Engines) import SwiftMMKV

#if canImport(Darwin)
  import Darwin
#elseif canImport(Android)
  import Android
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif

// Child process helper used by multi-process tests in `SwiftMMKVTests`.
// Usage: SwiftMMKVTestHelper <directory> <store-id> <notification-count>
let arguments = CommandLine.arguments
guard arguments.count == 4, let count = Int(arguments[3]), count >= 0 else {
  exit(2)
}

var configuration = MMKVConfiguration(
  id: MMKVStore.ID(rawValue: arguments[2]),
  directory: MMKVDirectory(path: arguments[1]),
  mode: .multiProcess,
  externalChanges: .notificationsOnly
)
configuration.engine = .swift

guard let store = try? MMKVStore(configuration) else {
  exit(3)
}
_ = store.count

func writeByte(_ byte: UInt8) -> Bool {
  var value = byte
  while true {
    let written = write(STDOUT_FILENO, &value, 1)
    if written == 1 { return true }
    if written < 0 && errno == EINTR { continue }
    return false
  }
}

func readByte() -> UInt8? {
  var value: UInt8 = 0
  while true {
    let countRead = read(STDIN_FILENO, &value, 1)
    if countRead == 1 { return value }
    if countRead < 0 && errno == EINTR { continue }
    return nil
  }
}

// Signal the parent process that the store is open and ready to write.
guard writeByte(UInt8(ascii: "R")) else { exit(4) }

for index in 0..<count {
  // Wait for the parent to acknowledge each notification before sending the next so all `count`
  // cross-process notifications are delivered and handled individually.
  guard readByte() != nil else { exit(5) }
  guard store.set(index, forKey: "notification.\(index)") else { exit(6) }
}

// Wait for the parent to close stdin after verifying the final notification.
_ = readByte()
store.close()
