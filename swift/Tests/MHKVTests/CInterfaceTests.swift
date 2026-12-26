import CMHKV
import Foundation
import MHKV
import Testing

/// The C interface, called the way a binding in another language would call it.
@Suite struct CInterfaceTests {
  // MARK: - Version And Status

  @Test func `Reports The Version Of The Header It Was Built With`() {
    #expect(mhkv_abi_version() == UInt32(MHKV_ABI_VERSION))
  }

  @Test func `Every Status Has A Message Of Its Own`() {
    let statuses = MHKV_OK...MHKV_SYNC_FAILED
    let messages = statuses.map { String(cString: mhkv_status_message($0)) }
    let unknown = String(cString: mhkv_status_message(9999))

    #expect(Set(messages).count == messages.count)
    #expect(!messages.contains(unknown))
    #expect(!messages.contains(""))
    #expect(!unknown.isEmpty)
  }

  // MARK: - Configuration

  @Test func `Opens A Store In A Temporary Directory`() throws {
    let configuration = mhkv_configuration_create_temporary()
    var handle: OpaquePointer?
    let status = mhkv_store_open(configuration, &handle)
    mhkv_configuration_destroy(configuration)
    defer { mhkv_store_destroy(handle) }

    #expect(status == MHKV_OK)
    let store = try #require(handle)
    #expect(mhkv_store_count(store) == 0)
    #expect(mhkv_store_set_bool(store, "flag", true, 0) == true)
    #expect(mhkv_store_count(store) == 1)
  }

  @Test func `A Configuration's Directory Is Copied With Its Terminator Into A Buffer It Fits`() {
    let configuration = mhkv_configuration_create(
      "/stores/first",
      MHKV_MODE_SINGLE_PROCESS
    )
    defer { mhkv_configuration_destroy(configuration) }

    var length = 0
    mhkv_configuration_directory(configuration, nil, 64, &length)
    #expect(length == "/stores/first".utf8.count)

    // The path fits without its terminator, so nothing is copied.
    var tooSmall = [CChar](repeating: 7, count: length)
    mhkv_configuration_directory(configuration, &tooSmall, tooSmall.count, &length)
    #expect(length == tooSmall.count)
    #expect(tooSmall == [CChar](repeating: 7, count: length))

    var roomy = [CChar](repeating: 7, count: length + 2)
    mhkv_configuration_directory(configuration, &roomy, roomy.count, &length)
    #expect(roomy == Array("/stores/first".utf8CString) + [7])

    mhkv_configuration_set_directory(configuration, "/stores/second")
    mhkv_configuration_directory(configuration, &roomy, roomy.count, &length)
    #expect(length == "/stores/second".utf8.count)
    #expect(roomy == Array("/stores/second".utf8CString))
  }

  @Test func `A Temporary Configuration Tells Which Directory It Made`() throws {
    let configuration = mhkv_configuration_create_temporary()
    defer { mhkv_configuration_destroy(configuration) }
    var length = 0
    mhkv_configuration_directory(configuration, nil, 0, &length)
    var buffer = [CChar](repeating: 7, count: length + 1)
    mhkv_configuration_directory(configuration, &buffer, buffer.count, &length)
    #expect(buffer.last == 0)
    let directory = String(decoding: buffer.dropLast().map { UInt8(bitPattern: $0) }, as: UTF8.self)
    #expect(!directory.isEmpty)
    #expect(mhkv_directory_contains_store(directory, "mmkv.default") == false)

    var handle: OpaquePointer?
    #expect(mhkv_store_open(configuration, &handle) == MHKV_OK)
    defer { mhkv_store_destroy(handle) }

    #expect(mhkv_directory_contains_store(directory, "mmkv.default") == true)
  }

  @Test func `A Store Opened Twice Shares Its Contents`() throws {
    let directory = temporaryRootDirectory()
    let first = try CStore(id: "shared", directory: directory)
    defer { first.destroy() }
    let second = try CStore(id: "shared", directory: directory)
    defer { second.destroy() }

    #expect(mhkv_store_set_string(first.handle, "username", "blob", 0) == true)

    #expect(second.string(forKey: "username") == "blob")
    #expect(try makeStore(id: "shared", rootDirectory: directory)["username"] == "blob")
  }

  @Test(arguments: mhkv_mode.available, [false, true])
  func `Conflicting Access Fails Even After The Last Handle Is Destroyed`(
    mode: mhkv_mode,
    isReadOnly: Bool
  ) throws {
    let directory = temporaryRootDirectory()
    try makeUnopenedStoreFiles(at: "\(directory)/shared")
    let configuration = mhkv_configuration_create(directory, mode)
    defer { mhkv_configuration_destroy(configuration) }
    mhkv_configuration_set_id(configuration, "shared")
    mhkv_configuration_set_read_only(configuration, !isReadOnly)

    func openMatching() throws -> CStore {
      try CStore(id: "shared", directory: directory, mode: mode) {
        mhkv_configuration_set_read_only($0, isReadOnly)
      }
    }

    let first = try openMatching()
    var handle: OpaquePointer?
    defer { mhkv_store_destroy(handle) }
    #expect(mhkv_store_open(configuration, &handle) == MHKV_OPEN_FAILED)
    #expect(handle == nil)
    #expect(first.string(forKey: "key") == "value")
    first.destroy()

    #expect(mhkv_store_open(configuration, &handle) == MHKV_OPEN_FAILED)
    #expect(handle == nil)
    let matching = try openMatching()
    defer { matching.destroy() }
    mhkv_store_close(matching.handle)
    #expect(mhkv_store_open(configuration, &handle) == MHKV_OK)
    let reopened = try #require(handle)
    #expect(mhkv_store_set_bool(reopened, "flag", true, 0) == isReadOnly)
    mhkv_store_close(reopened)
  }

  @Test func `An Unknown Mode Fails The Open Until It Is Replaced`() {
    let configuration = mhkv_configuration_create(temporaryRootDirectory(), 99)
    defer { mhkv_configuration_destroy(configuration) }
    var handle: OpaquePointer?
    defer { mhkv_store_destroy(handle) }

    #expect(mhkv_store_open(configuration, &handle) == MHKV_INVALID_ARGUMENT)
    #expect(handle == nil)

    mhkv_configuration_set_mode(configuration, MHKV_MODE_SINGLE_PROCESS)
    #expect(mhkv_store_open(configuration, &handle) == MHKV_OK)
    #expect(handle != nil)
  }

  #if os(WASI)
    @Test func `Multi-Process Mode Fails The Open`() {
      #expect(throws: CStatusError(status: MHKV_INVALID_ARGUMENT)) {
        try CStore(mode: MHKV_MODE_MULTI_PROCESS) { _ in }
      }
    }
  #endif

  @Test func `An Unknown Cipher, Recovery, Or File Protection Fails The Open`() {
    #expect(throws: CStatusError(status: MHKV_INVALID_ARGUMENT)) {
      try CStore { mhkv_configuration_set_file_protection($0, 99) }
    }
    #expect(throws: CStatusError(status: MHKV_INVALID_ARGUMENT)) {
      try CStore { mhkv_configuration_set_encryption($0, 99, "key", 3) }
    }
    #expect(throws: CStatusError(status: MHKV_INVALID_ARGUMENT)) {
      try CStore { mhkv_configuration_set_recovery($0, 99) }
    }
  }

  @Test(.needsFileLocks) func `A Store Opens With Each External Changes Configuration`() throws {
    let valid: [mhkv_external_changes] = [
      MHKV_EXTERNAL_CHANGES_DEFAULT,
      mhkv_external_changes_notifications_only(),
      mhkv_external_changes_polling(0.1, true),
      mhkv_external_changes_polling(0.05, false),
      mhkv_external_changes_polling(1e-9, false),
      mhkv_external_changes_manual()
    ]
    for option in valid {
      let store = try CStore(mode: MHKV_MODE_MULTI_PROCESS) {
        mhkv_configuration_set_external_changes($0, 99)
        mhkv_configuration_set_external_changes($0, option)
      }
      defer { store.destroy() }

      #expect(mhkv_store_set_string(store.handle, "name", "blob", 0) == true)
      #expect(store.string(forKey: "name") == "blob")
    }
  }

  @Test(.needsFileLocks) func `An Invalid External Changes Configuration Fails The Open`() {
    let invalid: [mhkv_external_changes] = [
      99,
      .max,
      mhkv_external_changes_polling(0, true),
      mhkv_external_changes_polling(-0.5, false),
      mhkv_external_changes_polling(.nan, true),
      mhkv_external_changes_polling(.infinity, true),
      mhkv_external_changes_polling(-.infinity, false)
    ]
    for option in invalid {
      #expect(throws: CStatusError(status: MHKV_INVALID_ARGUMENT)) {
        try CStore(mode: MHKV_MODE_MULTI_PROCESS) {
          mhkv_configuration_set_external_changes($0, option)
        }
      }
    }
  }

  @Test(.needsThreads) func `An Idle Store Reclaims Space Only When It Was Asked To`() throws {
    let idle = try CStore { mhkv_configuration_set_opportunistic_compaction($0, 0.01) }
    defer { idle.destroy() }
    let onDemand = try CStore()
    defer { onDemand.destroy() }

    // Overwriting one value fills most of the file with space that can be reclaimed.
    let size = mhkv_store_byte_size(idle.handle)
    for store in [idle, onDemand] {
      for byte in UInt8(0)..<5 {
        let value = [UInt8](repeating: byte, count: size / 6)
        #expect(mhkv_store_set_bytes(store.handle, "key", value, value.count, 0) == true)
      }
      #expect(mhkv_store_used_byte_size(store.handle) > size / 2)
    }

    let limit = ContinuousClock.now + .seconds(10)
    while mhkv_store_used_byte_size(idle.handle) > size / 2, ContinuousClock.now < limit {
      usleep(50_000)
    }
    #expect(mhkv_store_used_byte_size(idle.handle) < size / 2)
    #expect(mhkv_store_byte_size(idle.handle) == size)
    #expect(idle.bytes(forKey: "key") == [UInt8](repeating: 4, count: size / 6))
    #expect(mhkv_store_used_byte_size(onDemand.handle) > size / 2)
  }

  @Test func `An Idle Interval That Is Not Finite And Positive Fails The Open`() throws {
    for seconds in [0, -0.5, .nan, .infinity, -.infinity] {
      #expect(throws: CStatusError(status: MHKV_INVALID_ARGUMENT)) {
        try CStore { mhkv_configuration_set_opportunistic_compaction($0, seconds) }
      }
    }
    for seconds in [1e-9, 0.5, 1e300] {
      let store = try CStore {
        mhkv_configuration_set_opportunistic_compaction($0, .nan)
        mhkv_configuration_set_opportunistic_compaction($0, seconds)
      }
      defer { store.destroy() }

      #expect(mhkv_store_set_string(store.handle, "name", "blob", 0) == true)
      #expect(store.string(forKey: "name") == "blob")
    }
  }

  @Test(
    arguments: [
      MHKV_FILE_PROTECTION_COMPLETE_UNTIL_FIRST_USER_AUTHENTICATION,
      MHKV_FILE_PROTECTION_NONE,
      MHKV_FILE_PROTECTION_UNCHANGED
    ]
  )
  func `A Store Opens With Each File Protection`(protection: mhkv_file_protection) throws {
    let store = try CStore {
      mhkv_configuration_set_file_protection($0, 99)
      mhkv_configuration_set_file_protection($0, protection)
    }
    defer { store.destroy() }

    #expect(mhkv_store_set_string(store.handle, "name", "blob", 0) == true)
    #expect(store.string(forKey: "name") == "blob")
  }

  @Test func `An Encryption Key Of The Wrong Length Fails The Open`() {
    #expect(throws: CStatusError(status: MHKV_INVALID_ENCRYPTION_KEY)) {
      try CStore {
        mhkv_configuration_set_encryption($0, MHKV_ENCRYPTION_AES128, nil, 0)
      }
    }
    #expect(throws: CStatusError(status: MHKV_INVALID_ENCRYPTION_KEY)) {
      try CStore {
        let key = [UInt8](repeating: 1, count: 17)
        mhkv_configuration_set_encryption(
          $0,
          MHKV_ENCRYPTION_AES128,
          key,
          key.count
        )
      }
    }
  }

  @Test func `An Empty Identifier Fails The Open`() {
    #expect(throws: CStatusError(status: MHKV_OPEN_FAILED)) {
      try CStore(id: "")
    }
  }

  @Test func `The Directory Can Be Replaced Before Opening`() throws {
    let directory = temporaryRootDirectory()
    let store = try CStore(id: "moved", directory: temporaryRootDirectory()) {
      mhkv_configuration_set_directory($0, directory)
    }
    defer { store.destroy() }

    #expect(mhkv_store_set_bool(store.handle, "flag", true, 0) == true)
    #expect(mhkv_directory_contains_store(directory, "moved") == true)
  }

  @Test func `An Encrypted Store Keeps Its Values Out Of Its File`() throws {
    let directory = temporaryRootDirectory()
    let marker = "plain-text-marker"
    let plain = try CStore(id: "plain", directory: directory)
    defer { plain.destroy() }
    let encrypted = try CStore(id: "encrypted", directory: directory) {
      let key = Array("secret".utf8)
      mhkv_configuration_set_encryption(
        $0,
        MHKV_ENCRYPTION_AES256,
        key,
        key.count
      )
    }
    defer { encrypted.destroy() }

    #expect(mhkv_store_set_string(plain.handle, "key", marker, 0) == true)
    #expect(mhkv_store_set_string(encrypted.handle, "key", marker, 0) == true)

    #expect(encrypted.string(forKey: "key") == marker)
    let plainFile = try Data(contentsOf: URL(fileURLWithPath: "\(directory)/plain"))
    let encryptedFile = try Data(contentsOf: URL(fileURLWithPath: "\(directory)/encrypted"))
    #expect(plainFile.range(of: Data(marker.utf8)) != nil)
    #expect(encryptedFile.range(of: Data(marker.utf8)) == nil)
  }

  @Test func `A Read Only Store Reads But Does Not Write`() throws {
    let directory = temporaryRootDirectory()
    try makeUnopenedStoreFiles(at: "\(directory)/frozen")
    let store = try CStore(id: "frozen", directory: directory) {
      mhkv_configuration_set_read_only($0, true)
    }
    defer { store.destroy() }

    #expect(store.string(forKey: "key") == "value")
    #expect(mhkv_store_set_string(store.handle, "key", "changed", 0) == false)
    #expect(store.string(forKey: "key") == "value")
  }

  @Test func `The Item Size Limit Turns Large Values Away`() throws {
    let store = try CStore {
      mhkv_configuration_set_item_size_limit($0, 64)
      mhkv_configuration_set_compare_before_set($0, true)
      mhkv_configuration_set_recovery($0, MHKV_RECOVERY_RECOVER)
    }
    defer { store.destroy() }

    #expect(mhkv_store_set_string(store.handle, "small", "value", 0) == true)
    #expect(
      mhkv_store_set_string(store.handle, "large", String(repeating: "x", count: 256), 0)
        == false
    )
    #expect(mhkv_store_contains(store.handle, "small") == true)
    #expect(mhkv_store_contains(store.handle, "large") == false)
  }

  @Test func `The Expected Capacity Sizes The File`() throws {
    let store = try CStore {
      mhkv_configuration_set_expected_capacity($0, 1 << 20)
    }
    defer { store.destroy() }

    #expect(mhkv_store_set_bool(store.handle, "flag", true, 0) == true)
    #expect(mhkv_store_byte_size(store.handle) >= 1 << 20)
  }

  // MARK: - Values

  @Test func `Scalars Round Trip`() throws {
    let store = try CStore()
    defer { store.destroy() }

    #expect(mhkv_store_set_bool(store.handle, "bool", true, 0) == true)
    #expect(mhkv_store_set_int32(store.handle, "int32", .min, 0) == true)
    #expect(mhkv_store_set_uint32(store.handle, "uint32", .max, 0) == true)
    #expect(mhkv_store_set_int64(store.handle, "int64", .min, 0) == true)
    #expect(mhkv_store_set_uint64(store.handle, "uint64", .max, 0) == true)
    #expect(mhkv_store_set_float(store.handle, "float", 1.5, 0) == true)
    #expect(mhkv_store_set_double(store.handle, "double", -2.25, 0) == true)

    var bool = false
    var int32: Int32 = 0
    var uint32: UInt32 = 0
    var int64: Int64 = 0
    var uint64: UInt64 = 0
    var float: Float = 0
    var double: Double = 0
    #expect(mhkv_store_get_bool(store.handle, "bool", &bool) == true)
    #expect(mhkv_store_get_int32(store.handle, "int32", &int32) == true)
    #expect(mhkv_store_get_uint32(store.handle, "uint32", &uint32) == true)
    #expect(mhkv_store_get_int64(store.handle, "int64", &int64) == true)
    #expect(mhkv_store_get_uint64(store.handle, "uint64", &uint64) == true)
    #expect(mhkv_store_get_float(store.handle, "float", &float) == true)
    #expect(mhkv_store_get_double(store.handle, "double", &double) == true)
    #expect(bool)
    #expect(int32 == .min)
    #expect(uint32 == .max)
    #expect(int64 == .min)
    #expect(uint64 == .max)
    #expect(float == 1.5)
    #expect(double == -2.25)
  }

  @Test func `A Missing Key Reads Nothing And Leaves The Output Alone`() throws {
    let store = try CStore()
    defer { store.destroy() }

    var bool = true
    var int32: Int32 = 7
    var uint32: UInt32 = 7
    var int64: Int64 = 7
    var uint64: UInt64 = 7
    var float: Float = 7
    var double: Double = 7
    var string: [CChar] = [7, 7]
    var length = 7
    var bytes: [UInt8] = [7, 7]
    var count = 7
    var size = 7
    #expect(mhkv_store_get_bool(store.handle, "missing", &bool) == false)
    #expect(mhkv_store_get_int32(store.handle, "missing", &int32) == false)
    #expect(mhkv_store_get_uint32(store.handle, "missing", &uint32) == false)
    #expect(mhkv_store_get_int64(store.handle, "missing", &int64) == false)
    #expect(mhkv_store_get_uint64(store.handle, "missing", &uint64) == false)
    #expect(mhkv_store_get_float(store.handle, "missing", &float) == false)
    #expect(mhkv_store_get_double(store.handle, "missing", &double) == false)
    #expect(mhkv_store_get_string(store.handle, "missing", &string, 2, &length) == false)
    #expect(mhkv_store_get_bytes(store.handle, "missing", &bytes, 2, &count) == false)
    #expect(
      mhkv_store_get_strings(store.handle, "missing", &string, 2, &size, &count) == false
    )
    #expect(mhkv_store_value_size(store.handle, "missing", &size) == false)
    #expect(bool)
    #expect(int32 == 7)
    #expect(uint32 == 7)
    #expect(int64 == 7)
    #expect(uint64 == 7)
    #expect(float == 7)
    #expect(double == 7)
    #expect(string == [7, 7])
    #expect(length == 7)
    #expect(bytes == [7, 7])
    #expect(count == 7)
    #expect(size == 7)
  }

  @Test func `A String Is Copied With Its Terminator Into A Buffer It Fits`() throws {
    let store = try CStore()
    defer { store.destroy() }
    let text = "héllo wörld 👋"
    #expect(mhkv_store_set_string(store.handle, "greeting", text, 0) == true)

    var exact = [CChar](repeating: 7, count: text.utf8.count + 1)
    var roomy = [CChar](repeating: 7, count: text.utf8.count + 3)
    var length = 0
    #expect(
      mhkv_store_get_string(store.handle, "greeting", &exact, exact.count, &length) == true
    )
    #expect(length == text.utf8.count)
    #expect(exact == Array(text.utf8CString))

    length = 0
    #expect(
      mhkv_store_get_string(store.handle, "greeting", &roomy, roomy.count, &length) == true
    )
    #expect(length == text.utf8.count)
    #expect(roomy == Array(text.utf8CString) + [7, 7])
  }

  @Test func `A String That Does Not Fit Is Sized And Not Copied`() throws {
    let store = try CStore()
    defer { store.destroy() }
    #expect(mhkv_store_set_string(store.handle, "username", "blob", 0) == true)

    // Four bytes hold the string, but not its terminator.
    for capacity in [0, 1, 4] {
      var buffer = [CChar](repeating: 7, count: 4)
      var length = 0
      #expect(
        mhkv_store_get_string(store.handle, "username", &buffer, capacity, &length) == true
      )
      #expect(length == 4)
      #expect(buffer == [7, 7, 7, 7])
    }

    var length = 0
    var size = 0
    #expect(mhkv_store_get_string(store.handle, "username", nil, 0, &length) == true)
    #expect(mhkv_store_get_string(store.handle, "username", nil, 99, &size) == true)
    #expect(length == 4)
    #expect(size == 4)
  }

  @Test func `A String With An Embedded NUL Is Copied Whole`() throws {
    let directory = temporaryRootDirectory()
    let store = try CStore(directory: directory)
    defer { store.destroy() }
    try makeStore(rootDirectory: directory).set("a\0b", forKey: "text")

    var buffer = [CChar](repeating: 7, count: 4)
    var length = 0
    #expect(
      mhkv_store_get_string(store.handle, "text", &buffer, buffer.count, &length) == true
    )
    #expect(length == 3)
    #expect(buffer == [CChar(UInt8(ascii: "a")), 0, CChar(UInt8(ascii: "b")), 0])
  }

  @Test func `An Empty String Is A Value Of No Length`() throws {
    let store = try CStore()
    defer { store.destroy() }
    #expect(mhkv_store_set_string(store.handle, "empty", "", 0) == true)

    var buffer: [CChar] = [7]
    var length = 7
    #expect(mhkv_store_get_string(store.handle, "empty", &buffer, 1, &length) == true)
    #expect(length == 0)
    #expect(buffer == [0])
    #expect(store.string(forKey: "empty") == "")
  }

  @Test func `Bytes Are Copied Into A Buffer They Fit`() throws {
    let store = try CStore()
    defer { store.destroy() }
    let payload: [UInt8] = [0, 1, 2, 255, 0]
    #expect(mhkv_store_set_bytes(store.handle, "payload", payload, payload.count, 0) == true)

    var exact = [UInt8](repeating: 7, count: 5)
    var roomy = [UInt8](repeating: 7, count: 7)
    var count = 0
    #expect(mhkv_store_get_bytes(store.handle, "payload", &exact, exact.count, &count) == true)
    #expect(count == 5)
    #expect(exact == payload)

    count = 0
    #expect(mhkv_store_get_bytes(store.handle, "payload", &roomy, roomy.count, &count) == true)
    #expect(count == 5)
    #expect(roomy == payload + [7, 7])
  }

  @Test func `Bytes That Do Not Fit Are Sized And Not Copied`() throws {
    let store = try CStore()
    defer { store.destroy() }
    let payload: [UInt8] = [1, 2, 3, 4, 5]
    #expect(mhkv_store_set_bytes(store.handle, "payload", payload, payload.count, 0) == true)

    for capacity in [0, 1, 4] {
      var buffer = [UInt8](repeating: 7, count: 5)
      var count = 0
      #expect(mhkv_store_get_bytes(store.handle, "payload", &buffer, capacity, &count) == true)
      #expect(count == 5)
      #expect(buffer == [7, 7, 7, 7, 7])
    }

    var count = 0
    var size = 0
    #expect(mhkv_store_get_bytes(store.handle, "payload", nil, 99, &count) == true)
    #expect(mhkv_store_value_size(store.handle, "payload", &size) == true)
    #expect(count == 5)
    #expect(size == 5)
  }

  @Test func `Empty Bytes Are A Value Of No Size`() throws {
    let store = try CStore()
    defer { store.destroy() }
    #expect(mhkv_store_set_bytes(store.handle, "empty", nil, 0, 0) == true)

    var buffer: [UInt8] = [7]
    var count = 7
    var size = 7
    #expect(mhkv_store_get_bytes(store.handle, "empty", &buffer, 1, &count) == true)
    #expect(mhkv_store_value_size(store.handle, "empty", &size) == true)
    #expect(count == 0)
    #expect(size == 0)
    #expect(buffer == [7])
    #expect(store.bytes(forKey: "empty") == [])
  }

  @Test func `Bytes Larger Than A Page Round Trip`() throws {
    let store = try CStore()
    defer { store.destroy() }
    let payload = (0..<100_000).map { UInt8(truncatingIfNeeded: $0) }

    #expect(mhkv_store_set_bytes(store.handle, "payload", payload, payload.count, 0) == true)

    #expect(store.bytes(forKey: "payload") == payload)
  }

  @Test func `A String Is Read As Bytes Without Its Terminator`() throws {
    let store = try CStore()
    defer { store.destroy() }
    let utf8 = Array("ünï".utf8)
    #expect(mhkv_store_set_string(store.handle, "text", "ünï", 0) == true)
    #expect(mhkv_store_set_bytes(store.handle, "bytes", utf8, utf8.count, 0) == true)

    var size = 0
    #expect(mhkv_store_value_size(store.handle, "text", &size) == true)
    #expect(size == utf8.count)
    #expect(store.bytes(forKey: "text") == utf8)
    #expect(store.string(forKey: "bytes") == "ünï")
  }

  @Test func `Values Of An Encrypted Store Are Copied As They Were Written`() throws {
    let store = try CStore {
      let key = Array("secret".utf8)
      mhkv_configuration_set_encryption($0, MHKV_ENCRYPTION_AES256, key, key.count)
    }
    defer { store.destroy() }
    let small: [UInt8] = [1, 2, 3]
    let large = (0..<10_000).map { UInt8(truncatingIfNeeded: $0) }

    #expect(mhkv_store_set_bytes(store.handle, "small", small, small.count, 0) == true)
    #expect(mhkv_store_set_bytes(store.handle, "large", large, large.count, 0) == true)

    #expect(store.bytes(forKey: "small") == small)
    #expect(store.bytes(forKey: "large") == large)
  }

  @Test func `A Value With An Expiry Is Copied Without It`() throws {
    let store = try CStore()
    defer { store.destroy() }
    let payload: [UInt8] = [1, 2, 3]
    let later = mhkv_expiry_after(60)

    #expect(
      mhkv_store_set_bytes(store.handle, "payload", payload, payload.count, later) == true
    )
    #expect(mhkv_store_set_string(store.handle, "text", "blob", later) == true)

    #expect(store.bytes(forKey: "payload") == payload)
    #expect(store.string(forKey: "text") == "blob")
  }

  @Test func `String Lists Round Trip Packed`() throws {
    let store = try CStore()
    defer { store.destroy() }
    let tags = packed(["a", "", "ünï"])
    let blank = packed([""])

    #expect(mhkv_store_set_strings(store.handle, "tags", tags, tags.count, 0) == true)
    #expect(mhkv_store_set_strings(store.handle, "blank", blank, blank.count, 0) == true)
    #expect(mhkv_store_set_strings(store.handle, "none", nil, 0, 0) == true)

    var buffer = [CChar](repeating: 7, count: tags.count + 2)
    var size = 0
    var count = 0
    #expect(
      mhkv_store_get_strings(store.handle, "tags", &buffer, buffer.count, &size, &count)
        == true
    )
    #expect(size == tags.count)
    #expect(count == 3)
    #expect(buffer == tags + [7, 7])
    #expect(store.strings(forKey: "tags") == ["a", "", "ünï"])
    #expect(store.strings(forKey: "blank") == [""])
    #expect(store.strings(forKey: "none") == [])
  }

  @Test func `A Packed List May Leave Out Its Last Terminator`() throws {
    let store = try CStore()
    defer { store.destroy() }
    let tags = packed(["a", "bc"])

    #expect(mhkv_store_set_strings(store.handle, "tags", tags, tags.count - 1, 0) == true)
    #expect(mhkv_store_set_bool(store.handle, "a", true, 0) == true)
    #expect(mhkv_store_set_bool(store.handle, "bc", true, 0) == true)
    mhkv_store_remove_many(store.handle, tags, tags.count - 1)

    #expect(store.strings(forKey: "tags") == ["a", "bc"])
    #expect(store.keys() == ["tags"])
  }

  @Test func `A String List That Does Not Fit Is Sized And Not Copied`() throws {
    let store = try CStore()
    defer { store.destroy() }
    let tags = packed(["a", "bc"])
    #expect(mhkv_store_set_strings(store.handle, "tags", tags, tags.count, 0) == true)

    for capacity in [0, 1, 4] {
      var buffer = [CChar](repeating: 7, count: 5)
      var size = 0
      var count = 0
      #expect(
        mhkv_store_get_strings(store.handle, "tags", &buffer, capacity, &size, &count) == true
      )
      #expect(size == 5)
      #expect(count == 2)
      #expect(buffer == [7, 7, 7, 7, 7])
    }
  }

  @Test func `A Packed List Is The One The Swift Interface Reads And Writes`() throws {
    let directory = temporaryRootDirectory()
    let store = try CStore(directory: directory)
    defer { store.destroy() }
    let swiftStore = try makeStore(rootDirectory: directory)
    let tags = packed(["a", "b"])

    #expect(mhkv_store_set_strings(store.handle, "tags", tags, tags.count, 0) == true)
    swiftStore.set(["c", "d"], forKey: "more")

    #expect(swiftStore.value(forKey: "tags", as: [String].self) == ["a", "b"])
    #expect(store.strings(forKey: "more") == ["c", "d"])
  }

  @Test func `Values Are The Ones The Swift Interface Reads And Writes`() throws {
    let directory = temporaryRootDirectory()
    let store = try CStore(directory: directory)
    defer { store.destroy() }
    let swiftStore = try makeStore(rootDirectory: directory)

    #expect(mhkv_store_set_double(store.handle, "volume", 0.5, 0) == true)
    #expect(mhkv_store_set_string(store.handle, "username", "blob", 0) == true)
    swiftStore.set(Int64(42), forKey: "answer")

    var answer: Int64 = 0
    #expect(swiftStore.value(forKey: "volume", as: Double.self) == 0.5)
    #expect(swiftStore.value(forKey: "username", as: String.self) == "blob")
    #expect(mhkv_store_get_int64(store.handle, "answer", &answer) == true)
    #expect(answer == 42)
  }

  @Test func `Values Of Every Type Disappear After Their Expiry`() async throws {
    let store = try CStore()
    defer { store.destroy() }
    let bytes: [UInt8] = [1, 2, 3]
    let soon = mhkv_expiry_after(1)

    #expect(mhkv_store_set_string(store.handle, "kept", "kept", 0) == true)
    #expect(mhkv_store_set_bool(store.handle, "bool", true, soon) == true)
    #expect(mhkv_store_set_int32(store.handle, "int32", 1, soon) == true)
    #expect(mhkv_store_set_uint32(store.handle, "uint32", 1, soon) == true)
    #expect(mhkv_store_set_int64(store.handle, "int64", 1, soon) == true)
    #expect(mhkv_store_set_uint64(store.handle, "uint64", 1, soon) == true)
    #expect(mhkv_store_set_float(store.handle, "float", 1, soon) == true)
    #expect(mhkv_store_set_double(store.handle, "double", 1, soon) == true)
    #expect(mhkv_store_set_string(store.handle, "string", "abc", soon) == true)
    #expect(mhkv_store_set_bytes(store.handle, "bytes", bytes, bytes.count, soon) == true)
    #expect(mhkv_store_set_strings(store.handle, "strings", "a", 2, soon) == true)
    #expect(mhkv_store_count(store.handle) == 11)

    try await Task.sleep(for: .seconds(2.1))

    #expect(store.keys() == ["kept"])
    #expect(store.string(forKey: "string") == nil)
    #expect(store.string(forKey: "kept") == "kept")
  }

  @Test func `Releasing Nothing Does Nothing`() {
    mhkv_configuration_destroy(nil)
    mhkv_store_destroy(nil)
    mhkv_subscription_cancel(nil)
  }

  // MARK: - Expiry

  @Test func `A Zeroed Expiry Is The Store's Default`() {
    #expect(MHKV_EXPIRY_DEFAULT == 0)
    #expect(mhkv_expiry_never() != MHKV_EXPIRY_DEFAULT)
    #expect(mhkv_expiry_after(0) != MHKV_EXPIRY_DEFAULT)
    #expect(mhkv_expiry_at(0) != MHKV_EXPIRY_DEFAULT)
    #expect(mhkv_expiry_after(30) != mhkv_expiry_at(30))
    #expect(mhkv_expiry_after(30) == mhkv_expiry_after(30))
  }

  @Test func `A Store Keeps Its Values Until They Are Removed By Default`() throws {
    let store = try CStore()
    defer { store.destroy() }

    #expect(
      mhkv_store_set_bool(store.handle, "default", true, MHKV_EXPIRY_DEFAULT) == true
    )
    #expect(mhkv_store_set_bool(store.handle, "never", true, mhkv_expiry_never()) == true)

    #expect(mhkv_store_is_expiry_enabled(store.handle) == false)
  }

  @Test func `Values Expire After A Duration Or At A Moment`() async throws {
    let store = try CStore()
    defer { store.destroy() }
    let now = Date().timeIntervalSince1970

    #expect(mhkv_store_set_bool(store.handle, "kept", true, mhkv_expiry_never()) == true)
    #expect(
      mhkv_store_set_bool(store.handle, "later", true, mhkv_expiry_at(now + 3600)) == true
    )
    #expect(
      mhkv_store_set_bool(store.handle, "after", true, mhkv_expiry_after(1)) == true
    )
    #expect(
      mhkv_store_set_bool(store.handle, "at", true, mhkv_expiry_at(now + 1)) == true
    )
    #expect(mhkv_store_is_expiry_enabled(store.handle) == true)
    #expect(store.keys().sorted() == ["after", "at", "kept", "later"])

    try await Task.sleep(for: .seconds(3.1))

    #expect(store.keys().sorted() == ["kept", "later"])
  }

  @Test func `The Shortest Expiry Is One Second`() throws {
    let store = try CStore()
    defer { store.destroy() }

    #expect(mhkv_store_set_bool(store.handle, "none", true, mhkv_expiry_after(0)) == true)
    #expect(
      mhkv_store_set_bool(store.handle, "less", true, mhkv_expiry_after(-5)) == true
    )
    #expect(mhkv_store_set_bool(store.handle, "past", true, mhkv_expiry_at(0)) == true)
    #expect(
      mhkv_store_set_bool(store.handle, "never", true, mhkv_expiry_at(-.infinity)) == true
    )

    #expect(mhkv_store_is_expiry_enabled(store.handle) == true)
    #expect(store.keys().sorted() == ["less", "never", "none", "past"])
  }

  @Test func `An Expiry Later Than MMKV Can Record Is Never`() throws {
    let store = try CStore()
    defer { store.destroy() }
    let far = [
      mhkv_expiry_after(.infinity), mhkv_expiry_at(.infinity),
      mhkv_expiry_after(1e300), mhkv_expiry_at(1e12)
    ]

    for expiry in far {
      #expect(mhkv_store_set_bool(store.handle, "flag", true, expiry) == true)
    }

    #expect(mhkv_store_is_expiry_enabled(store.handle) == false)
  }

  @Test func `A Write With An Expiry No Function Made Stores Nothing`() throws {
    let store = try CStore()
    defer { store.destroy() }
    let bytes: [UInt8] = [1]

    for expiry in [1, 42, .max, mhkv_expiry_after(.nan), mhkv_expiry_at(.nan)] {
      #expect(mhkv_store_set_bool(store.handle, "bool", true, expiry) == false)
      #expect(mhkv_store_set_string(store.handle, "string", "blob", expiry) == false)
      #expect(mhkv_store_set_bytes(store.handle, "bytes", bytes, 1, expiry) == false)
      #expect(mhkv_store_set_strings(store.handle, "strings", "a", 2, expiry) == false)
    }

    #expect(mhkv_store_count(store.handle) == 0)
  }

  @Test func `A Store's Default Expiry Applies To Writes That Name None`() async throws {
    let store = try CStore {
      mhkv_configuration_set_default_expiry($0, mhkv_expiry_after(1))
    }
    defer { store.destroy() }

    #expect(mhkv_store_set_bool(store.handle, "default", true, 0) == true)
    #expect(mhkv_store_set_bool(store.handle, "kept", true, mhkv_expiry_never()) == true)
    #expect(
      mhkv_store_set_bool(store.handle, "later", true, mhkv_expiry_after(3600)) == true
    )
    #expect(store.keys().sorted() == ["default", "kept", "later"])

    try await Task.sleep(for: .seconds(2.1))

    #expect(store.keys().sorted() == ["kept", "later"])
  }

  @Test func `A Default Expiry That Is Not An Expiry Fails The Open`() {
    for expiry in [MHKV_EXPIRY_DEFAULT, 42, mhkv_expiry_after(.nan)] {
      #expect(throws: CStatusError(status: MHKV_INVALID_ARGUMENT)) {
        try CStore { mhkv_configuration_set_default_expiry($0, expiry) }
      }
    }
  }

  @Test func `A Default Expiry Can Be Replaced Before Opening`() throws {
    let store = try CStore {
      mhkv_configuration_set_default_expiry($0, 42)
      mhkv_configuration_set_default_expiry($0, mhkv_expiry_never())
    }
    defer { store.destroy() }

    #expect(mhkv_store_set_bool(store.handle, "flag", true, 0) == true)
    #expect(mhkv_store_is_expiry_enabled(store.handle) == false)
  }

  @Test func `Disabling Expiry Keeps Every Value That Has Not Expired`() throws {
    let store = try CStore()
    defer { store.destroy() }
    #expect(mhkv_store_set_bool(store.handle, "kept", true, 0) == true)
    #expect(
      mhkv_store_set_bool(store.handle, "later", true, mhkv_expiry_after(60)) == true
    )
    #expect(mhkv_store_is_expiry_enabled(store.handle) == true)

    #expect(mhkv_store_disable_expiry(store.handle) == MHKV_OK)

    #expect(mhkv_store_is_expiry_enabled(store.handle) == false)
    #expect(store.keys().sorted() == ["kept", "later"])
    #expect(mhkv_store_disable_expiry(store.handle) == MHKV_OK)
  }

  @Test func `A Read Only Store Cannot Have Its Expiry Disabled`() throws {
    // The copy in the backup has never been opened for writing in this process.
    let backup = temporaryRootDirectory()
    let writer = try CStore(id: "expiring")
    defer { writer.destroy() }
    #expect(
      mhkv_store_set_bool(writer.handle, "flag", true, mhkv_expiry_after(60)) == true
    )
    #expect(mhkv_store_back_up(writer.handle, backup) == MHKV_OK)
    let store = try CStore(id: "expiring", directory: backup) {
      mhkv_configuration_set_read_only($0, true)
    }
    defer { store.destroy() }

    #expect(mhkv_store_is_expiry_enabled(store.handle) == true)
    #expect(mhkv_store_disable_expiry(store.handle) == MHKV_DISABLE_EXPIRY_FAILED)
    #expect(mhkv_store_is_expiry_enabled(store.handle) == true)
  }

  // MARK: - Keys And Removal

  @Test func `Lists Counts And Removes Keys`() throws {
    let store = try CStore()
    defer { store.destroy() }
    for key in ["a", "b", "c", "d"] {
      #expect(mhkv_store_set_int32(store.handle, key, 1, 0) == true)
    }

    #expect(mhkv_store_count(store.handle) == 4)
    #expect(mhkv_store_contains(store.handle, "a") == true)
    #expect(mhkv_store_contains(store.handle, "z") == false)
    #expect(store.keys().sorted() == ["a", "b", "c", "d"])

    #expect(mhkv_store_remove(store.handle, "a") == true)
    #expect(mhkv_store_contains(store.handle, "a") == false)

    let doomed = packed(["b", "c", "missing"])
    mhkv_store_remove_many(store.handle, doomed, doomed.count)
    mhkv_store_remove_many(store.handle, nil, 0)
    #expect(store.keys() == ["d"])

    mhkv_store_remove_all(store.handle, true)
    #expect(mhkv_store_count(store.handle) == 0)
    #expect(store.keys() == [])
  }

  @Test func `Removing A Key Reports Whether It Had A Value`() throws {
    let store = try CStore()
    defer { store.destroy() }
    #expect(mhkv_store_set_bool(store.handle, "flag", true, 0) == true)

    #expect(mhkv_store_remove(store.handle, "flag") == true)
    #expect(mhkv_store_remove(store.handle, "flag") == false)
    #expect(mhkv_store_remove(store.handle, "missing") == false)
  }

  @Test func `Keys That Do Not Fit Are Sized And Not Copied`() throws {
    let store = try CStore()
    defer { store.destroy() }
    #expect(mhkv_store_set_bool(store.handle, "first", true, 0) == true)
    #expect(mhkv_store_set_bool(store.handle, "second", true, 0) == true)

    var buffer = [CChar](repeating: 7, count: 13)
    var size = 0
    var count = 0
    mhkv_store_keys(store.handle, &buffer, 12, &size, &count)
    #expect(size == 13)
    #expect(count == 2)
    #expect(buffer == [CChar](repeating: 7, count: 13))

    mhkv_store_keys(store.handle, &buffer, 13, &size, &count)
    #expect(size == 13)
    #expect(count == 2)
    #expect(unpacked(buffer).sorted() == ["first", "second"])
  }

  @Test func `The Keys Of A Store Can Be Passed Straight Back To Remove Them`() throws {
    let store = try CStore()
    defer { store.destroy() }
    for key in ["a", "b", "c"] {
      #expect(mhkv_store_set_int32(store.handle, key, 1, 0) == true)
    }

    var buffer = [CChar](repeating: 0, count: 64)
    var size = 0
    var count = 0
    mhkv_store_keys(store.handle, &buffer, buffer.count, &size, &count)
    #expect(mhkv_store_set_bool(store.handle, "later", true, 0) == true)
    mhkv_store_remove_many(store.handle, buffer, size)

    #expect(count == 3)
    #expect(store.keys() == ["later"])
  }

  /// Swift's `String` calls these two forms of "é" equal, and MMKV tells them apart.
  @Test func `Keys That Are Equivalent In Unicode Are Listed And Reported Apart`() throws {
    let store = try CStore()
    defer { store.destroy() }
    let composed = "\u{e9}"
    let decomposed = "e\u{301}"
    let both = Set([composed, decomposed].map { Array($0.utf8) })
    let under = Set(["\(composed).x", "\(decomposed).x"].map { Array($0.utf8) })
    let recorder = CCallbackRecorder()
    let keyRecorder = CCallbackRecorder()
    let subscriptions = [
      mhkv_store_subscribe(store.handle, recorder.context, CCallbackRecorder.onChange, nil),
      mhkv_store_subscribe_key(
        store.handle,
        composed,
        keyRecorder.context,
        CCallbackRecorder.onChange,
        nil
      )
    ]
    defer { subscriptions.forEach(mhkv_subscription_cancel) }

    #expect(mhkv_store_lock_exclusive(store.handle) == true)
    #expect(mhkv_store_set_int32(store.handle, decomposed, 1, 0) == true)
    #expect(mhkv_store_set_int32(store.handle, composed, 2, 0) == true)
    #expect(mhkv_store_unlock_exclusive(store.handle) == true)

    #expect(
      recorder.events.map { Array($0.utf8) } == [Array("key:\(decomposed),key:\(composed)".utf8)]
    )
    #expect(keyRecorder.events.map { Array($0.utf8) } == [Array("key:\(composed)".utf8)])
    #expect(mhkv_store_count(store.handle) == 2)
    #expect(store.keys().count == 2)
    #expect(Set(store.keys().map { Array($0.utf8) }) == both)
    #expect(store.keys(under: composed).map { Array($0.utf8) } == [Array(composed.utf8)])

    #expect(mhkv_store_set_int32(store.handle, "\(composed).x", 1, 0) == true)
    #expect(mhkv_store_set_int32(store.handle, "\(decomposed).x", 1, 0) == true)
    #expect(store.keys(under: "").count == 4)
    #expect(Set(store.keys(under: "").map { Array($0.utf8) }) == both.union(under))

    let list = packed(store.keys())
    mhkv_store_remove_many(store.handle, list, list.count)
    #expect(mhkv_store_count(store.handle) == 0)
  }

  @Test func `Imports The Contents Of Another Store`() throws {
    let source = try CStore()
    defer { source.destroy() }
    let destination = try CStore()
    defer { destination.destroy() }
    #expect(mhkv_store_set_string(source.handle, "a", "from source", 0) == true)
    #expect(mhkv_store_set_string(source.handle, "b", "from source", 0) == true)
    #expect(mhkv_store_set_string(destination.handle, "b", "from destination", 0) == true)
    #expect(mhkv_store_set_string(destination.handle, "c", "from destination", 0) == true)

    #expect(mhkv_store_import_all(destination.handle, source.handle) == 2)

    #expect(destination.keys().sorted() == ["a", "b", "c"])
    #expect(destination.string(forKey: "b") == "from source")
  }

  @Test func `Keys Under A Prefix Are Listed And Removed Together`() throws {
    let store = try CStore()
    defer { store.destroy() }
    for key in ["settings", "settings.theme", "settings.sync.isEnabled", "settingsTheme", "user"] {
      #expect(mhkv_store_set_bool(store.handle, key, true, 0) == true)
    }

    #expect(
      store.keys(under: "settings").sorted()
        == ["settings", "settings.sync.isEnabled", "settings.theme"]
    )
    #expect(store.keys(under: "settings.sync") == ["settings.sync.isEnabled"])
    #expect(store.keys(under: "missing").isEmpty)
    #expect(store.keys(under: "").count == 5)

    mhkv_store_remove_under(store.handle, "settings", nil)

    #expect(store.keys().sorted() == ["settingsTheme", "user"])
  }

  @Test func `Keys Under A Prefix Can Be Joined By Another Separator`() throws {
    let store = try CStore()
    defer { store.destroy() }
    for key in ["settings/theme", "settings.theme", "settings/sync/isEnabled"] {
      #expect(mhkv_store_set_bool(store.handle, key, true, 0) == true)
    }

    #expect(
      store.keys(under: "settings", separator: "/").sorted()
        == ["settings/sync/isEnabled", "settings/theme"]
    )

    mhkv_store_remove_under(store.handle, "settings", "/")

    #expect(store.keys() == ["settings.theme"])
  }

  @Test func `Keys Under A Prefix That Do Not Fit Are Sized And Not Copied`() throws {
    let store = try CStore()
    defer { store.destroy() }
    #expect(mhkv_store_set_bool(store.handle, "a.b", true, 0) == true)
    #expect(mhkv_store_set_bool(store.handle, "c", true, 0) == true)
    var buffer = [CChar](repeating: 7, count: 3)
    var size = 0
    var count = 0

    mhkv_store_keys_under(store.handle, "a", nil, &buffer, 3, &size, &count)

    #expect(size == 4)
    #expect(count == 1)
    #expect(buffer == [7, 7, 7])
  }

  // MARK: - Exclusive Access

  @Test func `Runs A Read Modify Write With The Lock Held`() throws {
    let store = try CStore()
    defer { store.destroy() }
    var calls = 0

    for _ in 0..<3 {
      mhkv_store_with_exclusive_lock(store.handle, &calls) { context, locked in
        context!.assumingMemoryBound(to: Int.self).pointee += 1
        var count: Int32 = 0
        _ = mhkv_store_get_int32(locked, "count", &count)
        _ = mhkv_store_set_int32(locked, "count", count + 1, 0)
        // The lock is recursive.
        mhkv_store_with_exclusive_lock(locked, nil) { _, nested in
          _ = mhkv_store_set_bool(nested, "nested", true, 0)
        }
      }
    }

    var count: Int32 = 0
    #expect(calls == 3)
    #expect(mhkv_store_get_int32(store.handle, "count", &count) == true)
    #expect(count == 3)
    #expect(mhkv_store_contains(store.handle, "nested") == true)
  }

  @Test func `Listeners Hear Of A Locked Batch Once It Is Done`() throws {
    let store = try CStore()
    defer { store.destroy() }
    let recorder = CCallbackRecorder()
    let subscription = mhkv_store_subscribe(
      store.handle,
      recorder.context,
      CCallbackRecorder.onChange,
      CCallbackRecorder.release
    )
    defer { mhkv_subscription_cancel(subscription) }

    mhkv_store_with_exclusive_lock(store.handle, recorder.context) { context, locked in
      let recorder = Unmanaged<CCallbackRecorder>.fromOpaque(context!).takeUnretainedValue()
      _ = mhkv_store_set_int32(locked, "a", 1, 0)
      _ = mhkv_store_set_int32(locked, "a", 2, 0)
      _ = mhkv_store_set_int32(locked, "b", 1, 0)
      recorder.record("body done")
    }

    #expect(recorder.events == ["body done", "key:a,key:b"])
  }

  @Test func `Runs A Read Modify Write Between A Lock And An Unlock`() throws {
    let store = try CStore()
    defer { store.destroy() }

    for _ in 0..<3 {
      #expect(mhkv_store_lock_exclusive(store.handle) == true)
      var count: Int32 = 0
      _ = mhkv_store_get_int32(store.handle, "count", &count)
      _ = mhkv_store_set_int32(store.handle, "count", count + 1, 0)
      // The lock is recursive, and can be taken inside the callback form and around it.
      #expect(mhkv_store_lock_exclusive(store.handle) == true)
      mhkv_store_with_exclusive_lock(store.handle, nil) { _, nested in
        _ = mhkv_store_set_bool(nested, "nested", true, 0)
      }
      #expect(mhkv_store_unlock_exclusive(store.handle) == true)
      #expect(mhkv_store_unlock_exclusive(store.handle) == true)
    }

    var count: Int32 = 0
    #expect(mhkv_store_get_int32(store.handle, "count", &count) == true)
    #expect(count == 3)
    #expect(mhkv_store_contains(store.handle, "nested") == true)
  }

  @Test func `Listeners Hear Of What A Lock Covered Once All Of It Is Given Up`() throws {
    let store = try CStore()
    defer { store.destroy() }
    let recorder = CCallbackRecorder()
    let subscription = mhkv_store_subscribe(
      store.handle,
      recorder.context,
      CCallbackRecorder.onChange,
      CCallbackRecorder.release
    )
    defer { mhkv_subscription_cancel(subscription) }

    #expect(mhkv_store_lock_exclusive(store.handle) == true)
    _ = mhkv_store_set_int32(store.handle, "a", 1, 0)
    #expect(mhkv_store_lock_exclusive(store.handle) == true)
    _ = mhkv_store_set_int32(store.handle, "a", 2, 0)
    _ = mhkv_store_set_int32(store.handle, "b", 1, 0)
    #expect(mhkv_store_unlock_exclusive(store.handle) == true)
    recorder.record("inner unlocked")
    _ = mhkv_store_set_int32(store.handle, "c", 1, 0)
    #expect(mhkv_store_unlock_exclusive(store.handle) == true)

    #expect(recorder.events == ["inner unlocked", "key:a,key:b,key:c"])
  }

  @Test(.needsThreads) func `Another Thread Waits For The Lock To Be Given Up`() throws {
    let store = try CStore()
    defer { store.destroy() }
    let recorder = CCallbackRecorder()
    let context = CReadingContext(store: store.handle, recorder: recorder)

    #expect(mhkv_store_lock_exclusive(store.handle) == true)
    let writer = Thread {
      _ = mhkv_store_set_bool(context.store, "flag", true, 0)
      context.recorder.record("wrote")
    }
    writer.start()
    usleep(100_000)
    recorder.record("unlocking")
    #expect(mhkv_store_unlock_exclusive(store.handle) == true)
    for _ in 0..<5000 where recorder.events.count < 2 {
      usleep(1000)
    }

    #expect(recorder.events == ["unlocking", "wrote"])
  }

  @Test func `An Unlock Without A Lock Does Nothing`() throws {
    let store = try CStore()
    defer { store.destroy() }

    #expect(mhkv_store_unlock_exclusive(store.handle) == false)

    #expect(mhkv_store_set_bool(store.handle, "flag", true, 0) == true)
    #expect(mhkv_store_lock_exclusive(store.handle) == true)
    #expect(mhkv_store_unlock_exclusive(store.handle) == true)
    #expect(mhkv_store_unlock_exclusive(store.handle) == false)
    #expect(mhkv_store_contains(store.handle, "flag") == true)
  }

  @Test(.needsThreads) func `An Unlock Gives Up Nothing That A Locked Body Holds`() throws {
    let store = try CStore()
    defer { store.destroy() }
    let recorder = CCallbackRecorder()
    let context = CReadingContext(store: store.handle, recorder: recorder)
    let pointer = Unmanaged.passUnretained(context).toOpaque()

    mhkv_store_with_exclusive_lock(store.handle, pointer) { pointer, store in
      let context = Unmanaged<CReadingContext>.fromOpaque(pointer!).takeUnretainedValue()
      let didUnlock = mhkv_store_unlock_exclusive(store)
      context.recorder.record("unlocked:\(didUnlock)")
      // The body still holds the lock, so a write from another thread waits for it to end.
      let writer = Thread {
        _ = mhkv_store_set_bool(context.store, "flag", true, 0)
        context.recorder.record("wrote")
      }
      writer.start()
      usleep(100_000)
      context.recorder.record("body done")
    }
    for _ in 0..<5000 where recorder.events.count < 3 {
      usleep(1000)
    }

    #expect(recorder.events == ["unlocked:false", "body done", "wrote"])
  }

  @Test(.needsThreads) func `An Unlock Gives Up Nothing That Another Thread Took`() throws {
    let store = try CStore()
    defer { store.destroy() }
    let recorder = CCallbackRecorder()
    let context = CReadingContext(store: store.handle, recorder: recorder)

    #expect(mhkv_store_lock_exclusive(store.handle) == true)
    let other = Thread {
      context.recorder.record("unlocked:\(mhkv_store_unlock_exclusive(context.store))")
    }
    other.start()
    for _ in 0..<5000 where recorder.events.isEmpty {
      usleep(1000)
    }

    #expect(recorder.events == ["unlocked:false"])
    #expect(mhkv_store_unlock_exclusive(store.handle) == true)
    #expect(mhkv_store_unlock_exclusive(store.handle) == false)
  }

  @Test(.needsFileLocks) func `A Lock On A Suspended Or Closed Store Takes Nothing`() throws {
    let store = try CStore(
      id: "lock-\(UUID().uuidString)",
      mode: MHKV_MODE_MULTI_PROCESS
    )
    defer { store.destroy() }

    mhkv_store_suspend(store.handle)
    #expect(mhkv_store_lock_exclusive(store.handle) == false)
    #expect(mhkv_store_set_bool(store.handle, "flag", true, 0) == false)
    // Nothing was taken, so resuming does not wait for the lock, and the unlock that
    // balances it gives nothing up.
    mhkv_store_resume(store.handle)
    #expect(mhkv_store_lock_exclusive(store.handle) == true)
    #expect(mhkv_store_set_bool(store.handle, "flag", true, 0) == true)
    #expect(mhkv_store_unlock_exclusive(store.handle) == true)
    #expect(mhkv_store_unlock_exclusive(store.handle) == false)

    mhkv_store_close(store.handle)
    #expect(mhkv_store_lock_exclusive(store.handle) == false)
    #expect(mhkv_store_contains(store.handle, "flag") == false)
    #expect(mhkv_store_unlock_exclusive(store.handle) == false)
  }

  // MARK: - Changes

  @Test func `A Subscription Hears Of Every Operation Until It Is Cancelled`() throws {
    let store = try CStore()
    defer { store.destroy() }
    let recorder = CCallbackRecorder()
    let subscription = mhkv_store_subscribe(
      store.handle,
      recorder.context,
      CCallbackRecorder.onChange,
      CCallbackRecorder.release
    )

    #expect(mhkv_store_set_string(store.handle, "username", "blob", 0) == true)
    #expect(mhkv_store_set_bool(store.handle, "flag", true, 0) == true)
    #expect(mhkv_store_remove(store.handle, "username") == true)
    #expect(recorder.events == ["key:username", "key:flag", "key:username"])
    #expect(recorder.releases == 0)

    mhkv_subscription_cancel(subscription)
    #expect(recorder.releases == 1)

    #expect(mhkv_store_set_bool(store.handle, "flag", false, 0) == true)
    #expect(recorder.events.count == 3)
    #expect(recorder.releases == 1)
  }

  @Test func `A Key Subscription Only Hears Of Its Key`() throws {
    let store = try CStore()
    defer { store.destroy() }
    let recorder = CCallbackRecorder()
    let subscription = mhkv_store_subscribe_key(
      store.handle,
      "username",
      recorder.context,
      CCallbackRecorder.onChange,
      CCallbackRecorder.release
    )

    #expect(mhkv_store_set_bool(store.handle, "flag", true, 0) == true)
    #expect(mhkv_store_set_string(store.handle, "username", "blob", 0) == true)
    #expect(recorder.events == ["key:username"])

    mhkv_subscription_cancel(subscription)
    #expect(recorder.releases == 1)
  }

  @Test func `A Prefix Subscription Only Hears Of The Keys Under It`() throws {
    let store = try CStore()
    defer { store.destroy() }
    let recorder = CCallbackRecorder()
    let subscription = mhkv_store_subscribe_under(
      store.handle,
      "settings",
      nil,
      recorder.context,
      CCallbackRecorder.onChange,
      CCallbackRecorder.release
    )

    #expect(mhkv_store_set_bool(store.handle, "user", true, 0) == true)
    #expect(mhkv_store_set_bool(store.handle, "settingsTheme", true, 0) == true)
    #expect(mhkv_store_set_bool(store.handle, "settings", true, 0) == true)
    #expect(mhkv_store_set_bool(store.handle, "settings.theme", true, 0) == true)
    #expect(mhkv_store_remove(store.handle, "settings.theme") == true)
    #expect(
      recorder.events == ["key:settings", "key:settings.theme", "key:settings.theme"]
    )

    mhkv_subscription_cancel(subscription)
    #expect(recorder.releases == 1)
  }

  @Test func `A Prefix Subscription Takes A Separator, And An Empty Prefix Hears All`() throws {
    let store = try CStore()
    defer { store.destroy() }
    let slashes = CCallbackRecorder()
    let all = CCallbackRecorder()
    let first = mhkv_store_subscribe_under(
      store.handle,
      "settings",
      "/",
      slashes.context,
      CCallbackRecorder.onChange,
      nil
    )
    let second = mhkv_store_subscribe_under(
      store.handle,
      "",
      nil,
      all.context,
      CCallbackRecorder.onChange,
      nil
    )

    #expect(mhkv_store_set_bool(store.handle, "settings.theme", true, 0) == true)
    #expect(mhkv_store_set_bool(store.handle, "settings/theme", true, 0) == true)

    #expect(slashes.events == ["key:settings/theme"])
    #expect(all.events == ["key:settings.theme", "key:settings/theme"])
    mhkv_subscription_cancel(first)
    mhkv_subscription_cancel(second)
  }

  @Test func `A Prefix Subscription Hears Once Of Each Operation, With Its Keys`() throws {
    let store = try CStore()
    defer { store.destroy() }
    let recorder = CCallbackRecorder()
    let subscription = mhkv_store_subscribe_under(
      store.handle,
      "settings",
      nil,
      recorder.context,
      CCallbackRecorder.onChange,
      CCallbackRecorder.release
    )

    mhkv_store_with_exclusive_lock(store.handle, nil) { _, locked in
      _ = mhkv_store_set_string(locked, "settings.theme", "dark", 0)
      _ = mhkv_store_set_double(locked, "settings.fontSize", 16, 0)
      _ = mhkv_store_set_bool(locked, "user", false, 0)
    }
    #expect(recorder.events == ["key:settings.theme,key:settings.fontSize"])

    mhkv_store_with_exclusive_lock(store.handle, nil) { _, locked in
      _ = mhkv_store_set_bool(locked, "user", true, 0)
    }
    #expect(recorder.events.count == 1)

    mhkv_store_remove_under(store.handle, "settings", nil)
    #expect(recorder.events.count == 2)
    #expect(
      Set(recorder.events[1].split(separator: ","))
        == ["key:settings.theme", "key:settings.fontSize"]
    )

    mhkv_subscription_cancel(subscription)
    #expect(mhkv_store_set_bool(store.handle, "settings", true, 0) == true)
    #expect(recorder.events.count == 2)
    #expect(recorder.releases == 1)
  }

  @Test func `A Prefix Subscription Reads A Whole Value From Its Callback`() throws {
    let store = try CStore()
    defer { store.destroy() }
    let recorder = CCallbackRecorder()
    let reading = CReadingContext(store: store.handle, recorder: recorder)
    let subscription = mhkv_store_subscribe_under(
      store.handle,
      "point",
      nil,
      Unmanaged.passUnretained(reading).toOpaque(),
      { context, batch in
        let reading = Unmanaged<CReadingContext>.fromOpaque(context!).takeUnretainedValue()
        var (x, y): (Int32, Int32) = (0, 0)
        _ = mhkv_store_get_int32(reading.store, "point.x", &x)
        _ = mhkv_store_get_int32(reading.store, "point.y", &y)
        reading.recorder.record("\(batch.pointee.key_count) keys: \(x),\(y)")
      },
      nil
    )

    mhkv_store_with_exclusive_lock(store.handle, nil) { _, locked in
      _ = mhkv_store_set_int32(locked, "point.x", 1, 0)
      _ = mhkv_store_set_int32(locked, "point.y", 2, 0)
    }

    #expect(recorder.events == ["2 keys: 1,2"])
    mhkv_subscription_cancel(subscription)
  }

  @Test(.needsFileLocks) func `A Change From Outside Reaches The Subscriptions Its Keys Are Under`()
    throws
  {
    let (first, second) = try makeLinkedStores(mode: .multiProcess)
    let configuration = first.configuration
    let store = try CStore(
      id: configuration.id.rawValue,
      directory: configuration.directory.path,
      mode: MHKV_MODE_MULTI_PROCESS
    )
    defer { store.destroy() }
    let recorder = CCallbackRecorder()
    let subscription = mhkv_store_subscribe_under(
      store.handle,
      "settings",
      "/",
      recorder.context,
      CCallbackRecorder.onChange,
      nil
    )

    #expect(mhkv_store_set_bool(store.handle, "settings.theme", true, 0) == true)
    #expect(recorder.events.isEmpty)
    #expect(mhkv_store_set_bool(store.handle, "settings/theme", true, 0) == true)
    #expect(recorder.events == ["key:settings/theme"])

    second.set("blob", forKey: "username")
    mhkv_store_check_for_external_changes(store.handle)
    #expect(recorder.events == ["key:settings/theme"])

    second.set("blob", forKey: "settings/name")
    mhkv_store_check_for_external_changes(store.handle)

    #expect(recorder.events == ["key:settings/theme", "external-key:settings/name"])
    mhkv_subscription_cancel(subscription)
  }

  @Test func `A Subscription Works Without A Context Or A Release`() throws {
    let store = try CStore()
    defer { store.destroy() }
    let subscription = mhkv_store_subscribe(store.handle, nil, { _, _ in }, nil)

    #expect(mhkv_store_set_bool(store.handle, "flag", true, 0) == true)

    mhkv_subscription_cancel(subscription)
  }

  @Test func `A Batch Says Which Keys It May Have Changed`() throws {
    let store = try CStore()
    defer { store.destroy() }
    let recorder = CCallbackRecorder()
    let subscription = mhkv_store_subscribe(
      store.handle,
      recorder.context,
      { context, batch in
        let candidates = [
          mhkv_change_batch_has_change_candidate(batch, "settings.theme"),
          mhkv_change_batch_has_change_candidates_under(batch, "settings", nil),
          mhkv_change_batch_has_change_candidates_under(batch, "settings", "/"),
          mhkv_change_batch_has_change_candidate(batch, "other")
        ]
        CCallbackRecorder.from(context)
          .record(candidates.map { $0 ? "yes" : "no" }.joined(separator: ","))
      },
      nil
    )

    #expect(mhkv_store_set_bool(store.handle, "settings.theme", true, 0) == true)
    mhkv_store_close(store.handle)

    // A whole-store batch may have changed any key.
    #expect(recorder.events == ["yes,yes,no,no", "yes,yes,yes,yes"])
    mhkv_subscription_cancel(subscription)
  }

  @Test(.needsFileLocks) func `Subscriptions Hear Of Changes From Outside`() throws {
    let (first, second) = try makeLinkedStores(mode: .multiProcess)
    let configuration = first.configuration
    let store = try CStore(
      id: configuration.id.rawValue,
      directory: configuration.directory.path,
      mode: MHKV_MODE_MULTI_PROCESS
    )
    defer { store.destroy() }
    let recorder = CCallbackRecorder()
    let all = mhkv_store_subscribe(
      store.handle,
      recorder.context,
      CCallbackRecorder.onChange,
      CCallbackRecorder.release
    )
    let keyed = mhkv_store_subscribe_key(
      store.handle,
      "username",
      recorder.context,
      CCallbackRecorder.onChange,
      CCallbackRecorder.release
    )
    defer {
      mhkv_subscription_cancel(all)
      mhkv_subscription_cancel(keyed)
    }

    second.set("blob", forKey: "other")
    mhkv_store_check_for_external_changes(store.handle)
    #expect(recorder.events == ["external-key:other"])

    second.set("blob", forKey: "username")
    mhkv_store_check_for_external_changes(store.handle)

    #expect(
      recorder.events == ["external-key:other", "external-key:username", "external-key:username"]
    )
  }

  // MARK: - Suspension

  @Test(.needsFileLocks) func `A Suspended Store Turns Operations Away Until It Is Resumed`() throws
  {
    let store = try CStore(
      id: "suspension-\(UUID().uuidString)",
      mode: MHKV_MODE_MULTI_PROCESS
    )
    defer { store.destroy() }
    #expect(mhkv_store_set_string(store.handle, "username", "blob", 0) == true)
    #expect(mhkv_store_is_suspended(store.handle) == false)

    mhkv_store_suspend(store.handle)

    let key = Array("secret".utf8)
    #expect(mhkv_store_is_suspended(store.handle) == true)
    #expect(store.string(forKey: "username") == nil)
    #expect(mhkv_store_set_string(store.handle, "username", "changed", 0) == false)
    #expect(mhkv_store_count(store.handle) == 0)
    #expect(
      mhkv_store_rekey(store.handle, MHKV_ENCRYPTION_AES128, key, key.count)
        == MHKV_STORE_IS_SUSPENDED
    )
    #expect(
      mhkv_store_back_up(store.handle, temporaryRootDirectory())
        == MHKV_STORE_IS_SUSPENDED
    )
    #expect(mhkv_store_disable_expiry(store.handle) == MHKV_STORE_IS_SUSPENDED)
    #expect(mhkv_store_is_expiry_enabled(store.handle) == false)

    mhkv_store_resume(store.handle)

    #expect(mhkv_store_is_suspended(store.handle) == false)
    #expect(store.string(forKey: "username") == "blob")
  }

  @Test func `A Single Process Store Is Never Suspended`() throws {
    let store = try CStore()
    defer { store.destroy() }

    mhkv_store_suspend(store.handle)

    #expect(mhkv_store_is_suspended(store.handle) == false)
    #expect(mhkv_store_set_bool(store.handle, "flag", true, 0) == true)
    mhkv_store_resume(store.handle)
  }

  // MARK: - Closing

  @Test func `A Closed Store Turns Everything Away And Can Be Removed`() throws {
    let directory = temporaryRootDirectory()
    let store = try CStore(id: "settings", directory: directory)
    defer { store.destroy() }
    #expect(mhkv_store_set_string(store.handle, "name", "blob", 0) == true)
    #expect(mhkv_store_is_closed(store.handle) == false)

    mhkv_store_close(store.handle)
    #expect(mhkv_store_sync(store.handle) == MHKV_STORE_IS_CLOSED)
    mhkv_store_close(store.handle)

    #expect(mhkv_store_is_closed(store.handle) == true)
    #expect(mhkv_store_is_suspended(store.handle) == false)
    #expect(store.string(forKey: "name") == nil)
    #expect(store.keys().isEmpty)
    #expect(mhkv_store_count(store.handle) == 0)
    #expect(mhkv_store_set_string(store.handle, "name", "blob", 0) == false)
    #expect(mhkv_store_disable_expiry(store.handle) == MHKV_STORE_IS_CLOSED)
    #expect(
      mhkv_store_back_up(store.handle, temporaryRootDirectory())
        == MHKV_STORE_IS_CLOSED
    )
    var didRemove = false
    #expect(
      mhkv_directory_remove_store(directory, "settings", &didRemove) == MHKV_OK
    )
    #expect(didRemove)
  }

  @Test func `Destroying A Handle Leaves Its Store Open`() throws {
    let directory = temporaryRootDirectory()
    let first = try CStore(id: "settings", directory: directory)
    let second = try CStore(id: "settings", directory: directory)
    defer { second.destroy() }
    #expect(mhkv_store_set_string(first.handle, "name", "blob", 0) == true)

    first.destroy()

    #expect(mhkv_store_is_closed(second.handle) == false)
    #expect(second.string(forKey: "name") == "blob")
    #expect(
      mhkv_directory_remove_store(directory, "settings", nil) == MHKV_STORE_IS_OPEN
    )
  }

  @Test func `Closing A Store Closes Every Handle Over Its Files`() throws {
    let directory = temporaryRootDirectory()
    let first = try CStore(id: "settings", directory: directory)
    let second = try CStore(id: "settings", directory: directory)
    defer {
      first.destroy()
      second.destroy()
    }

    mhkv_store_close(first.handle)

    #expect(mhkv_store_is_closed(second.handle) == true)
  }

  @Test func `A Closed Store Can Be Opened Again`() throws {
    let directory = temporaryRootDirectory()
    let store = try CStore(id: "settings", directory: directory)
    #expect(mhkv_store_set_string(store.handle, "name", "blob", 0) == true)
    mhkv_store_close(store.handle)
    store.destroy()

    let reopened = try CStore(id: "settings", directory: directory)
    defer { reopened.destroy() }

    #expect(mhkv_store_is_closed(reopened.handle) == false)
    #expect(reopened.string(forKey: "name") == "blob")
  }

  @Test(.needsThreads) func `Closing A Locked Store Closes It Once The Lock Is Given Up`() throws {
    let directory = temporaryRootDirectory()
    let store = try CStore(id: "settings", directory: directory)
    defer { store.destroy() }
    let context = CReadingContext(store: store.handle, recorder: CCallbackRecorder())

    #expect(mhkv_store_lock_exclusive(store.handle) == true)
    let started = DispatchSemaphore(value: 0)
    let finished = DispatchSemaphore(value: 0)
    let writer = Thread {
      started.signal()
      // Waits for the lock, or is turned away if a busy machine only runs it after the close.
      _ = mhkv_store_set_bool(context.store, "waited", true, 0)
      finished.signal()
    }
    writer.start()
    started.wait()
    usleep(100_000)
    mhkv_store_close(store.handle)

    #expect(mhkv_store_is_closed(store.handle) == true)
    #expect(mhkv_store_set_string(store.handle, "name", "blob", 0) == true)
    #expect(
      mhkv_directory_remove_store(directory, "settings", nil) == MHKV_STORE_IS_OPEN
    )
    #expect(mhkv_store_unlock_exclusive(store.handle) == true)
    // Closing again waits for the writer, and for the files to be closed.
    mhkv_store_close(store.handle)
    #expect(mhkv_directory_remove_store(directory, "settings", nil) == MHKV_OK)
    // The writer uses the handle, which must outlive it.
    try #require(finished.wait(timeout: .now() + deadlockTimeout) == .success)
  }

  @Test func `Closing Tells Listeners Once And Releases Their Contexts`() throws {
    let store = try CStore()
    defer { store.destroy() }
    let recorder = CCallbackRecorder()
    let subscription = mhkv_store_subscribe(
      store.handle,
      recorder.context,
      CCallbackRecorder.onChange,
      CCallbackRecorder.release
    )

    mhkv_store_close(store.handle)
    #expect(mhkv_store_set_bool(store.handle, "flag", true, 0) == false)

    #expect(recorder.events == ["closed"])
    #expect(recorder.releases == 1)
    mhkv_subscription_cancel(subscription)
    #expect(recorder.releases == 1)
  }

  // MARK: - Maintenance

  @Test func `Reports Sizes And Survives A Trim And A Sync`() throws {
    let store = try CStore()
    defer { store.destroy() }
    #expect(mhkv_store_set_string(store.handle, "username", "blob", 0) == true)

    #expect(mhkv_store_byte_size(store.handle) > 0)
    #expect(mhkv_store_used_byte_size(store.handle) > 0)
    #expect(
      mhkv_store_used_byte_size(store.handle) <= mhkv_store_byte_size(store.handle)
    )

    mhkv_store_trim(store.handle)
    mhkv_store_release_memory(store.handle)
    #expect(mhkv_store_sync(store.handle) == MHKV_OK)

    #expect(store.string(forKey: "username") == "blob")
  }

  @Test func `Rekeys A Store And Keeps Its Values`() throws {
    let directory = temporaryRootDirectory()
    let store = try CStore(directory: directory)
    defer { store.destroy() }
    let marker = "plain-text-marker"
    let path = URL(fileURLWithPath: "\(directory)/mmkv.default")
    let key = Array("secret".utf8)
    #expect(mhkv_store_set_string(store.handle, "key", marker, 0) == true)

    #expect(
      mhkv_store_rekey(store.handle, MHKV_ENCRYPTION_AES256, key, key.count)
        == MHKV_OK
    )
    #expect(store.string(forKey: "key") == marker)
    #expect(try Data(contentsOf: path).range(of: Data(marker.utf8)) == nil)

    #expect(
      mhkv_store_rekey(store.handle, MHKV_ENCRYPTION_NONE, nil, 0)
        == MHKV_OK
    )
    #expect(store.string(forKey: "key") == marker)
    #expect(try Data(contentsOf: path).range(of: Data(marker.utf8)) != nil)
  }

  @Test func `Rekeying Reports What Is Wrong With Its Arguments`() throws {
    let store = try CStore()
    defer { store.destroy() }

    #expect(mhkv_store_rekey(store.handle, 99, "key", 3) == MHKV_INVALID_ARGUMENT)
    #expect(
      mhkv_store_rekey(store.handle, MHKV_ENCRYPTION_AES128, nil, 0)
        == MHKV_INVALID_ENCRYPTION_KEY
    )
  }

  // MARK: - Backups

  @Test func `Backs Up And Restores A Store`() throws {
    let directory = temporaryRootDirectory()
    let backup = temporaryRootDirectory()
    let store = try CStore(id: "settings", directory: directory)
    defer { store.destroy() }
    #expect(mhkv_store_set_string(store.handle, "username", "blob", 0) == true)

    #expect(mhkv_store_back_up(store.handle, backup) == MHKV_OK)
    #expect(mhkv_directory_contains_store(backup, "settings") == true)
    #expect(mhkv_directory_is_store_valid(backup, "settings") == true)

    #expect(mhkv_store_set_string(store.handle, "username", "changed", 0) == true)
    var didRestore = false
    #expect(mhkv_store_restore(store.handle, backup, &didRestore) == MHKV_OK)
    #expect(didRestore)
    #expect(store.string(forKey: "username") == "blob")

    #expect(mhkv_store_restore(store.handle, backup, nil) == MHKV_OK)
  }

  @Test func `Restoring From A Directory Without A Copy Restores Nothing`() throws {
    let store = try CStore()
    defer { store.destroy() }
    #expect(mhkv_store_set_string(store.handle, "username", "blob", 0) == true)

    var didRestore = true
    #expect(
      mhkv_store_restore(store.handle, temporaryRootDirectory(), &didRestore)
        == MHKV_OK
    )

    #expect(!didRestore)
    #expect(store.string(forKey: "username") == "blob")
  }

  @Test func `A Store Cannot Be Backed Up Into Its Own Directory`() throws {
    let directory = temporaryRootDirectory()
    let store = try CStore(directory: directory)
    defer { store.destroy() }
    #expect(mhkv_store_set_bool(store.handle, "flag", true, 0) == true)

    var didRestore = true
    #expect(
      mhkv_store_back_up(store.handle, directory)
        == MHKV_BACKUP_IS_STORE_DIRECTORY
    )
    #expect(
      mhkv_store_restore(store.handle, directory, &didRestore)
        == MHKV_BACKUP_IS_STORE_DIRECTORY
    )
    #expect(didRestore)
  }

  // MARK: - Directories

  @Test func `Finds Checks And Removes The Stores Of A Directory`() throws {
    let directory = temporaryRootDirectory()
    try makeUnopenedStoreFiles(at: "\(directory)/first")

    #expect(mhkv_directory_contains_store(directory, "first") == true)
    #expect(mhkv_directory_is_store_valid(directory, "first") == true)
    #expect(mhkv_directory_contains_store(directory, "second") == false)
    #expect(mhkv_directory_is_store_valid(directory, "second") == false)

    var didRemove = false
    #expect(
      mhkv_directory_remove_store(directory, "first", &didRemove) == MHKV_OK
    )
    #expect(didRemove)
    #expect(mhkv_directory_contains_store(directory, "first") == false)

    #expect(
      mhkv_directory_remove_store(directory, "first", &didRemove) == MHKV_OK
    )
    #expect(!didRemove)
    #expect(mhkv_directory_remove_store(directory, "first", nil) == MHKV_OK)
  }

  @Test func `An Open Store Cannot Be Removed`() throws {
    let directory = temporaryRootDirectory()
    try makeUnopenedStoreFiles(at: "\(directory)/closed")
    let store = try CStore(id: "open", directory: directory)
    defer { store.destroy() }
    #expect(mhkv_store_set_bool(store.handle, "flag", true, 0) == true)

    var didRemove = false
    var count = 7
    #expect(
      mhkv_directory_remove_store(directory, "open", &didRemove)
        == MHKV_STORE_IS_OPEN
    )
    #expect(
      mhkv_directory_remove_all_stores(directory, &count)
        == MHKV_STORES_ARE_OPEN
    )

    #expect(!didRemove)
    #expect(count == 7)
    #expect(mhkv_directory_contains_store(directory, "open") == true)
    #expect(mhkv_directory_contains_store(directory, "closed") == false)
  }

  @Test func `Backs Up Restores And Removes Every Store Of A Directory`() throws {
    let directory = temporaryRootDirectory()
    let backup = temporaryRootDirectory()
    try makeUnopenedStoreFiles(at: "\(directory)/first")
    try makeUnopenedStoreFiles(at: "\(directory)/second")

    var count = 0
    #expect(
      mhkv_directory_back_up_all_stores(directory, backup, &count) == MHKV_OK
    )
    #expect(count == 2)
    #expect(mhkv_directory_contains_store(backup, "first") == true)
    #expect(mhkv_directory_contains_store(backup, "second") == true)

    #expect(mhkv_directory_remove_all_stores(directory, &count) == MHKV_OK)
    #expect(count == 2)
    #expect(mhkv_directory_contains_store(directory, "first") == false)

    #expect(
      mhkv_directory_restore_all_stores(directory, backup, &count) == MHKV_OK
    )
    #expect(count == 2)
    #expect(mhkv_directory_is_store_valid(directory, "first") == true)
    #expect(mhkv_directory_is_store_valid(directory, "second") == true)

    #expect(mhkv_directory_remove_all_stores(directory, nil) == MHKV_OK)
    #expect(
      mhkv_directory_back_up_all_stores(directory, backup, nil) == MHKV_OK
    )
    #expect(
      mhkv_directory_restore_all_stores(directory, backup, nil) == MHKV_OK
    )
  }

  @Test func `Backs Up And Restores One Store Of A Directory`() throws {
    let directory = temporaryRootDirectory()
    let backup = temporaryRootDirectory()
    try makeUnopenedStoreFiles(at: "\(directory)/first")

    var didBackUp = false
    var didRestore = false
    #expect(
      mhkv_directory_back_up_store(directory, "first", backup, &didBackUp)
        == MHKV_OK
    )
    #expect(didBackUp)
    #expect(
      mhkv_directory_back_up_store(directory, "missing", backup, &didBackUp)
        == MHKV_OK
    )
    #expect(!didBackUp)

    #expect(mhkv_directory_remove_store(directory, "first", nil) == MHKV_OK)
    #expect(
      mhkv_directory_restore_store(directory, "first", backup, &didRestore)
        == MHKV_OK
    )
    #expect(didRestore)
    #expect(mhkv_directory_is_store_valid(directory, "first") == true)
    #expect(
      mhkv_directory_restore_store(directory, "missing", backup, &didRestore)
        == MHKV_OK
    )
    #expect(!didRestore)

    #expect(
      mhkv_directory_back_up_store(directory, "first", directory, nil)
        == MHKV_BACKUP_IS_STORE_DIRECTORY
    )
    #expect(
      mhkv_directory_restore_store(directory, "first", directory, nil)
        == MHKV_BACKUP_IS_STORE_DIRECTORY
    )
  }
}
