# mhkv

> [!IMPORTANT]
> This README is currently slop.

A Swift implementation of [MMKV](https://github.com/Tencent/MMKV), Tencent's memory-mapped
key-value store, for native apps on Apple platforms and Android, and for WebAssembly. It reads and writes the files
MMKV does, and shares them with MMKV the way MMKV's own processes share them.

It exists for teams moving an app from React Native to native code. A store written by
[react-native-mmkv](https://github.com/mrousavy/react-native-mmkv) can be read and written from
Swift, in the same app and at the same time, without converting any data.

```swift
import MHKV

let store = try MMKVStore(
  MMKVConfiguration(
    directory: MMKVDirectory(path: "/path/to/app/files/mmkv"),
    mode: .singleProcess
  )
)

store.set("blob", forKey: "username")
store["volume"] = 0.8

let username = store.value(forKey: "username", as: String.self)
let volume = store["volume", as: Double.self] ?? 1
```

## Installation

```swift
dependencies: [
  .package(url: "https://github.com/mhayes853/mhkv", branch: "main")
],
targets: [
  .target(name: "App", dependencies: [.product(name: "MHKV", package: "mhkv")])
]
```

The package needs Swift 6.3 or later. It is written in Swift, with a little C for AES and
checksums, so it needs neither C++ interoperability nor a C++ standard library.

## Values

MMKV files record no types, so a value is read by naming the type it was written with. Types that
can be stored conform to `MMKVValue`: `Bool`, `Int`, `UInt`, `Int32`, `UInt32`, `Int64`, `UInt64`,
`Float`, `Double`, `String`, `[UInt8]`, and `[String]`. `Int` and `UInt` are stored as 64-bit
integers on every platform.

A type backed by one of those conforms through its raw value, and any other type picks an encoding
by reading and writing through `MMKVValueReader` and `MMKVValueWriter`:

```swift
enum Theme: String, MMKVValue {
  case light, dark
}

struct UserID: MMKVValue {
  var rawValue: Int64

  init?(from reader: borrowing MMKVValueReader) {
    guard let rawValue = reader.int64() else { return nil }
    self.rawValue = rawValue
  }

  func write(to writer: inout MMKVValueWriter) -> Bool {
    writer.set(self.rawValue)
  }
}

store.set(Theme.dark, forKey: "theme")
store["user"] = UserID(rawValue: 7)
```

An integer is stored in its own encoding, which JavaScript cannot read. That includes an integer
literal, which is an `Int`:

```swift
store.set(5, forKey: "count")    // A 64-bit integer, which JavaScript cannot read.
store.set(5.0, forKey: "count")  // A `Double`, which it can.
```

An integer that shares its key with JavaScript is stored as a `Double` instead, through
`MMKVNumber`, which is spelled from the integer type it holds:

```swift
extension MMKVStore.DefaultedKey where Value == Int.MMKVNumber {
  static let launches = Self("launches", default: 0)
}

store[.launches] += 1
store.set(Int.MMKVNumber(5), forKey: "count")
```

`MMKVNumber` is itself a `BinaryInteger`, so it does arithmetic, compares, and converts to and from
other integers as the integer it holds does.

A type that holds an integer can store it the same way. A type with an integer raw value sets
`integerEncoding`, and a type with its own conformance calls `set(number:)` on the writer and
`number(as:)` on the reader:

```swift
enum Priority: Int, MMKVValue {
  case low, high
  static let integerEncoding = MMKVIntegerEncoding.number
}

struct UserID: MMKVValue {
  var rawValue: Int64

  init?(from reader: borrowing MMKVValueReader) {
    guard let rawValue = reader.number(as: Int64.self) else { return nil }
    self.rawValue = rawValue
  }

  func write(to writer: inout MMKVValueWriter) -> Bool {
    writer.set(number: self.rawValue)
  }
}
```

An integer that a `Double` cannot hold exactly, which starts beyond 2 to the power of 53, is not
stored, and a stored number that is not a whole number reads as `nil`.

Raw bytes are read through a `RawSpan` without being copied, straight out of the mapped file
when the store is not encrypted:

```swift
let count = store.withBytes(forKey: "avatar") { $0.byteCount }
```

The body runs with the store's lock held, so that nothing moves the bytes under it. It must not
use the store, which stops the process, and it should be short, because other threads that use
the store wait for it. To keep the bytes, read the key as `[UInt8]`, or copy them into a buffer
with `copyBytes(forKey:into:)`.

`set(unsafeBytes:forKey:)` and `withUnsafeBytes(forKey:)` do the same with an
`UnsafeRawBufferPointer`, for handing bytes to and from C.

## Expiring values

A value can be given an expiry when it is written. An expired key reads as if it had been
removed, and is left out of `keys` and `count`:

```swift
store.set("123456", forKey: "otp", expiry: .after(.seconds(30)))
store.set(token, forKey: "token", expiry: .at(secondsSince1970: claims.exp))
store.set(token, forKey: "token", expiry: .at(response.expiresAt))  // A `Date`, with `Foundation`.
```

Every write takes an `expiry:`, typed keys, batches and `Codable` values included. A write
without one has the store's default, which is to keep the value until it is removed:

```swift
var configuration = MMKVConfiguration(directory: directory, mode: .singleProcess)
configuration.defaultExpiry = .after(.seconds(3600))
let cache = try MMKVStore(configuration)

cache.set(page, forKey: "home")                       // Kept for an hour.
cache.set(page, forKey: "pinned", expiry: .never)     // Kept until it is removed.
```

- An expiry is rounded up to a whole second, and the shortest is one second. A value written
  after the moment it expires at is kept for one second.
- MMKV records the second a key expires at in 32 bits, by the device's clock. An expiry past the
  last moment it can record, in 2106, is no expiry, and changing the clock moves every expiry.
- The default belongs to the `MMKVStore` it was configured on, and not to the store's files. It
  applies to that store's writes alone, and values that are already stored keep their expiry.
- Nothing reports the moment a key expires. A change listener, a subscription to the key and a
  SwiftUI view reading it hear nothing until the key is next written or removed.
- The first write that expires rewrites the store's file in a format that records an expiry for
  every key. `isExpiryEnabled` tells whether the file is in it. `disableExpiry()` rewrites the
  file back, dropping the keys that have expired and keeping every other key for good.

## Codable values

A `Codable` value is stored whole under one key, in whatever form a coder gives it:

```swift
try store.encode(Settings(fontSize: 16), forKey: "settings")
let settings = try store.decode(Settings.self, forKey: "settings")

try store.encode(feed, forKey: "feed", with: PropertyListEncoder())
let feed = try store.decode(Feed.self, forKey: "feed", with: PropertyListDecoder())
```

With the `Foundation` trait the coder defaults to JSON, which is how React Native apps store
objects. Any coder works if it conforms to `MMKVTopLevelEncoder` or `MMKVTopLevelDecoder` and
its output is an `MMKVValue`, such as `Data`, `String`, or `[UInt8]`. Both methods throw the
coder's errors, and `decode` returns `nil` only when the key has no value.

### Spreading a value over keys

A `Codable` value can also be stored with a key for each of its properties, named by a prefix and
the path to the property. This is how to read and write keys that a React Native app stores one
by one, as one value:

```swift
struct Settings: Codable {
  var fontSize: Double
  var theme: String?
  var sync: Sync
}

try store.encode(settings, intoKeysUnder: "settings")
// settings.fontSize = 16.0, settings.theme = "dark", settings.sync.isEnabled = true

let settings = try store.decode(Settings.self, fromKeysUnder: "settings")
let maybe = try store.decode(Settings?.self, fromKeysUnder: "settings")  // nil with no such keys
```

The defaults store values as JavaScript does, and `MMKVKeyCodingOptions` changes them:

- Every number is a `Double`. `numbers: .native` stores each integer type in its own form.
- A property whose type is an `MMKVValue`, yours or the package's, is stored as it is under a key
  of its own, so `store.value(forKey:as:)` reads it back with the same type. That includes a type
  with an integer raw value, which follows its `integerEncoding` and not `numbers`.
- An array is stored whole under one key, as a JSON string with the `Foundation` trait. Without
  it only arrays of strings can be stored, unless `arrays: .coded(encoder:decoder:)` names a coder.
  `[UInt8]` and `Data` are always stored as bytes.
- Names are joined with `"."`, or with `separator`. An empty prefix makes the properties top-level
  keys. A name that contains the separator is not escaped.

The value is encoded before anything is written, then written under one exclusive lock.

Several values can be stored or read at once. All of them are encoded before any is written, and
the store's keys are listed at most once for the whole batch:

```swift
try store.encode(intoKeysUnder: ("settings", settings), ("profile", profile))

let (settings, profile) = try store.decode(
  fromKeysUnder: ("settings", Settings.self), ("profile", Profile?.self)
)
```

A compiler-written `Encodable` conformance skips a property that is `nil`, so nothing is written
to its key. Encoding therefore removes the keys under the prefix that the value did not write, so
that reading the value back gives what was encoded:

```swift
settings.theme = nil
try store.encode(settings, intoKeysUnder: "settings")
store.contains("settings.theme")  // false
```

Every key under the prefix is taken to belong to the value. **Under an empty prefix that is
every key in the store**, so encoding there removes everything else the store holds:

```swift
store.set(true, forKey: "hasOnboarded")
try store.encode(settings, intoKeysUnder: "")
store.contains("hasOnboarded")  // false
```

Pass `removingOtherKeys: false` to remove nothing, when other keys share the prefix or the
prefix is empty. It also saves reading every key in the store, which removing takes.
`removeValues(underKey:)` removes a prefix and everything under it:

```swift
try store.encode(settings, intoKeysUnder: "", removingOtherKeys: false)
store.removeValues(underKey: "settings")
store.removeValues(underKeys: ["settings", "profile"])
```

`keys(underKey:)` returns the same keys instead of removing them, and `subscribe(underKey:)`
runs whenever one of them may have changed, which makes a value spread over several keys
observable as one:

```swift
store.keys(underKey: "settings")  // ["settings.theme", "settings.sync.isEnabled"]

let subscription = store.subscribe(underKey: "settings") { batch in
  // A batch names only the keys at or under "settings".
  settings = try? batch.decode(Settings.self, fromKeysUnder: "settings")
}
```

The subscription runs once for each operation that changes such keys, after everything the
operation writes is written, so the closure above never reads a value that is half written.

`subscribe(fromKeysUnder:as:)` does the decoding too, and `values(fromKeysUnder:as:)` gives the
same values as an `AsyncSequence`:

```swift
let subscription = store.subscribe(fromKeysUnder: "settings", as: Settings.self) { result in
  settings = (try? result.get()) ?? Settings()
}

for try await settings in store.values(fromKeysUnder: "settings", as: Settings?.self) {
  apply(settings ?? Settings())
}
```

Both read the value the way `decode(_:fromKeysUnder:)` does. A type that needs keys the store
does not have is a failure, which ends the sequence, so observe an optional if the keys may be
missing.

## Typed keys

The string APIs above are the quickest to use. A typed key writes a key's name and the type of
its value once, so that every use agrees:

```swift
extension MMKVStore.Key where Value == String {
  static let username: Self = "username"
  static func draft(_ postID: Int) -> Self { "draft.\(postID)" }
}

store[.username] = "blob"
let draft = store[.draft(42)]  // String?
store.removeValue(for: .username)
```

A typed key reads and writes exactly what the string APIs do with the same name, so the two can
be mixed, and a key can name a value written from JavaScript. `contains`, `set(_:for:)`,
`value(for:)`, `subscribe(for:)` and `values(for:)` take a key as well.

A `DefaultedKey` reads a default instead of `nil` when the store has no value:

```swift
extension MMKVStore.DefaultedKey where Value == Double {
  static let volume = Self("volume", default: 0.5)
}

let volume = store[.volume]  // Double
store[.volume] = 0.8
```

A `CodedKey` holds a `Codable` value and the coders that store it. Reading and writing throw
what the coders throw, so a coded key is used through methods rather than a subscript:

```swift
extension MMKVStore.CodedKey where Value == Settings {
  static let settings = Self("settings")
}
extension MMKVStore.CodedKey where Value == Feed {
  static let feed = Self("feed", encoder: PropertyListEncoder(), decoder: PropertyListDecoder())
}

try store.set(Settings(fontSize: 16), for: .settings)
let settings = try store.value(for: .settings)  // Settings?
```

With the `Foundation` trait a coded key made from a name alone stores JSON, as `encode` and
`decode` do. Such keys share one `JSONEncoder` and one `JSONDecoder` with default settings; pass
your own coders for anything else.

A `DefaultedCodedKey` adds a default, which is read only when the key is missing. A stored
value that does not decode is still thrown.

```swift
extension MMKVStore.DefaultedCodedKey where Value == Settings {
  static let settings = Self("settings", default: Settings())
}
```

Every kind of key can be followed with `subscribe(for:)` and `values(for:)`. A defaulted key
delivers its default in place of a missing value, and a coded key's listener is given a `Result`,
since it cannot throw:

```swift
for await volume in store.values(for: .volume) {  // Double, from the DefaultedKey
  player.volume = volume
}

let subscription = store.subscribe(for: .settings) { result in
  switch result {
  case .success(let settings): apply(settings)
  case .failure(let error): report(error)
  }
}
```

`subscribe(for:)` also takes two or more keys of one kind, and delivers their values together,
once for each operation that changes any of them. Coded keys deliver a `Result` each, so one value
that does not decode does not hide the others:

```swift
let subscription = store.subscribe(for: .username, .avatarURL) { username, avatarURL in
  header.show(username: username, avatarURL: avatarURL)
}
```

To follow keys of different kinds together, read them from the batch `subscribe(_:)` gives.

See [Change listeners](#change-listeners) for when these run.

Two things to know about coded keys that are given their coders:

- The coders must be classes, as `JSONEncoder`, `JSONDecoder` and the property list coders are.
- Two coded keys are equal when they have the same name and the same coder objects. A key built
  in a `static func` should take its coders from a shared `static let` rather than create new
  ones on each call.

Give a defaulted key a different name from a plain key over the same value type, since
`store.contains(.volume)` is ambiguous when both exist.

## Keys, removal, and locking

```swift
store.keys                                  // [String], in no particular order
store.contains("username")
store.removeValue(forKey: "username")
store.removeAll { $0.hasPrefix("cache.") }

// A read-modify-write that nothing else can interleave with.
store.withExclusiveLock { store in
  let count = store.value(forKey: "launchCount", as: Double.self) ?? 0
  store.set(count + 1, forKey: "launchCount")
}
```

MMKV tells keys apart by their UTF-8 bytes, and Swift's `String` by canonical equivalence. So
`"\u{e9}"` and `"e\u{301}"`, the two forms of "é", are two keys of a store with a value each, and are
equal as strings. The store and its listeners tell them apart, and so do typed keys, but a
`Set<String>` or a dictionary cannot, so the dictionaries of `values(forKeys:)` and
`subscribe(forKeys:as:)` hold only one of them.

To read or write several keys of one type at once, pass them together. The store is locked once
for the whole batch, which for a multi-process store means taking the file lock once instead of
once for each key, and listeners are told after every value is written:

```swift
store.set(["score.1": 10.0, "score.2": 12.5])
let scores = store.values(forKeys: ["score.1", "score.2"], as: Double.self)  // [String: Double]
```

Keys of different types go in as pairs. With string keys, a read pairs each key with its type and
a write pairs it with its value:

```swift
store.set(("username", "blob"), ("volume", 0.8))
let (username, volume) = store.values(forKeys: ("username", String.self), ("volume", Double.self))
```

[Typed keys](#typed-keys) carry their types already:

```swift
store.set((.username, "blob"), (.draft(42), "Hello"))
let (username, draft) = store.values(forKeys: .username, .draft(42))  // (String?, String?)
let (volume, theme) = store.values(forKeys: .volume, .theme)          // defaulted: (Double, String)
try store.set((.settings, settings), (.feed, feed))                   // coded keys
```

A batch of coded keys encodes every value before it stores anything, so nothing is stored when
one of them does not encode. Each of these takes keys of one kind. For a batch that mixes kinds,
or mixes writes with removals, use `withExclusiveLock`: it locks once however much its body does,
and listeners are told about the keys it changed once it returns.

A batch is not atomic if the process is killed during it: the values written by then are kept.

`update` reads a value, lets a closure change it, and writes the result under the same lock, so
that a counter or a toggle loses nothing to another thread or process:

```swift
store.update(forKey: "launchCount", as: Int.self) { $0 = ($0 ?? 0) + 1 }
store.update(for: .launchCount) { $0 += 1 }            // DefaultedKey<Int>
try store.update(for: .settings) { $0.theme = .dark }  // DefaultedCodedKey<Settings>
try store.update(keysUnder: "settings", as: Settings.self) { $0.theme = "dark" }
try store.update(jsonForKey: "settings", as: Settings.self) { $0?.theme = .dark }  // Foundation
```

The closure gets `nil` for a key without a value, or the default of a defaulted key, and setting
an optional value to `nil` removes the key. Nothing is written if the closure throws. The write
gives the key a new expiry, since the one it had cannot be read back. A suspended or closed store
does not run the closure: the versions that cannot throw return `false`, and the others throw.

A store's file grows as values are written and does not shrink by itself. `byteSize` is the size
of the file, `usedByteSize` is how much of it holds data, and `trim()` rewrites the file without
the space that removed and overwritten values left behind:

```swift
if store.byteSize > 4 * 1024 * 1024 {
  store.trim()
}
```

For sustained overwrites, you can let a store reserve more space as it fills up. The first
open selects both growth and compaction policies for all handles to the store.

```swift
let events = try MMKVStore(
  MMKVConfiguration(
    id: "events",
    directory: directory,
    mode: .singleProcess,
    growth: .adaptive(upTo: 4 * 1024 * 1024)
  )
)
```

By default the file grows to fit live records, the next write and a reserve for future
appends. Adaptive growth starts at the same size. When two compactions within a second
can each reclaim at least a quarter of the file and leave the usual reserve, the second
can double the file size. The `upTo` limit rounds down to whole pages and applies only
to this extra growth. Ordinary growth and `expectedCapacity` can exceed it.

Adaptive growth reduces how often a write has to compact the file. Compaction still
runs synchronously. A larger file can use more disk space and memory and take longer
to reopen. Use `trim()` to reclaim unused space. Adaptive growth applies only to
writable single-process stores without encryption or key expiration.

For bursts of writes, you can independently let a writable single-process store reclaim
space between bursts.

```swift
let cache = try MMKVStore(
  MMKVConfiguration(
    id: "cache",
    directory: directory,
    mode: .singleProcess,
    compaction: .opportunistic
  )
)
```

The default, `.onDemand`, schedules no background work. With `.opportunistic`, a nearly
full store can rewrite its live records after at least 500 ms without reads or writes.
Use `.opportunistic(after: .seconds(2))` to change the idle interval. Currently an append
that fills at least 80% of the file schedules a check. The worker skips a rewrite unless
it can reclaim at least a quarter of the file.

The rewrite keeps the file's capacity and uses the same journal as a foreground rewrite.
It can increase disk activity, and reads or writes arriving during it wait for it to finish.
A write that runs out of room still makes space synchronously. Read-only and multi-process
stores ignore this option. Closing the store or calling `releaseMemory()` cancels pending checks.

Call `try store.sync()` when a write needs to survive a power loss. It flushes the data before
confirming the size and checksum in the metadata, even after `releaseMemory()`. A
`.syncFailed` error means the flush could not be confirmed. You can retry it. Suspended and
closed stores throw their usual errors. In C, check the status returned by
`mhkv_store_sync` (available since ABI version 3).

A store also keeps its contents in memory. `releaseMemory()` lets go of that, and of the store's
mapping of its file, without losing anything: the next read or write loads the file again. Call
it for a large or seldom used store when the system reports that memory is short.

```swift
cacheStore.releaseMemory()
```

## Store directories

An `MMKVDirectory` names the directory a store's files live in, and answers questions about the
stores in it without opening them.

```swift
let directory = MMKVDirectory(path: "/path/to/app/files/mmkv")

directory.containsStore(id: "session")  // false until the store is first opened
try directory.removeStore(id: "session")
```

Stores are named by `MMKVStore.ID`, which a string literal converts to. Extend it to keep your
app's store names in one place:

```swift
extension MMKVStore.ID {
  static let session: Self = "session"
  static func user(_ userID: String) -> Self { "user.\(userID)" }
}

try directory.removeStore(id: .user("42"))
```

`MMKVStore.ID.default` is `mmkv.default`, the store react-native-mmkv opens when it is given no
identifier. An identifier that is only known at runtime is made with
`MMKVStore.ID(rawValue:)`.

`stores` lists what the directory holds, and `removeAllStores()` deletes all of it:

```swift
for entry in try directory.stores {
  print(entry.id ?? "unnamed", entry.relativePath)
}
try directory.removeAllStores()
```

A store's files are named after its identifier. An identifier that cannot be a file name,
because it contains one of `\ / : * ? " < > |`, is stored under a hash of itself, so the entry
for such a store has no `id`. `entry.isStore(id:)` still recognises it, and it can still be
removed.

New identifiers ending in `.crc` or `.journal` use the same hashed layout, regardless of case.
This keeps `notes.crc` and `notes.journal` separate from the files used by `notes`. No lookup
table is needed. The C++ core uses plain names for these suffixes, so avoid them for shared
stores. Swift keeps an existing plain pair in place and refuses to open a conflicting store.
If the same file could belong to both stores, resolve the overlap before opening either.

A store that is open in this process cannot be removed: `removeStore(id:)` throws an
`MMKVError` with the code `.storeIsOpen`. A store stays open once an `MMKVStore` has been
created for it, until it is closed, so close a store before removing it, or empty an open one
with `removeAll()`. `removeAllStores()` removes every store that is not open and then throws an
`MMKVError` with the code `.storesAreOpen`, whose message names the ones it left.

Opening the same directory and identifier twice in one process shares the open store.
All handles must agree on `isReadOnly`, which defaults to `false`. A conflicting open throws
`.openFailed` and leaves the existing handles unchanged. To switch between read-only and
writable access, call `close()` first.

### Closing a store

`close()` releases a store's memory and its files, so that the store can be removed, or
restored over by its directory:

```swift
userStore.close()
try directory.removeStore(id: .user("42"))
```

A closed store stays closed. It behaves as a suspended store does, for good:

- Reads return `nil`, and `keys` and `count` are empty.
- Writes and removals do nothing, and return `false` where they return a result.
- Throwing operations throw an `MMKVError` with the code `.storeIsClosed`.

To use the store again, make a new `MMKVStore` from its configuration. That one reads the
files as they then are, and may open them with another mode or encryption key.

Closing waits for the operations other threads have under way, so a value that is being
encoded into several keys is written whole. Every `MMKVStore` over the same files is closed
together, since they share the open files. Their listeners are told once more, of an external
change, because every value now reads as `nil`, and are told nothing after that; `changes` and
the sequences of a key's values end.

Inside `withExclusiveLock`, `close()` returns without waiting. The rest of the body can still read
and write, and the files are closed after the body returns, so remove the store after that.

`isClosed` says whether a store has been closed. The Observation framework tracks it, as it
tracks `isSuspended`, so a SwiftUI view that reads it is drawn again when the store closes.

For a store that does not need to last, such as one for a test or a preview, use a temporary
directory. Every call makes a new one, so the store starts empty:

```swift
let store = try MMKVStore.temporary()

var configuration = MMKVConfiguration.temporary()  // to change anything else about the store
let directory = MMKVDirectory.temporary()          // to open several stores side by side
```

It is a store like any other, in a new directory inside the system's temporary directory, and
it lasts until the system clears that. On Android this relies on `TMPDIR`, which recent versions
set to the app's cache directory; on one that does not, set it at launch or use a directory in
the cache directory.

`importAll(from:)` copies one store's keys and values into another, replacing the keys the
destination already has. The two stores may differ in mode and encryption:

```swift
let imported = store.importAll(from: legacyStore)
```

### Backups

A store is backed up by copying its files into another directory, and restored by copying them
back:

```swift
let backups = MMKVDirectory(path: documentsPath + "/mmkv-backup")

try store.backUp(to: backups)
try store.restore(from: backups)  // false if the backup has no copy of this store
```

`MMKVDirectory` does the same for a store by identifier, whether or not it is open, and for
every store in a directory:

```swift
try directory.backUpStore(id: "settings", to: backups)
try directory.restoreStore(id: "settings", from: backups)

try directory.backUpAllStores(to: backups)
try directory.restoreAllStores(from: backups)
```

- A backup is a directory of stores like any other, so its stores can be listed, opened to look
  at what they hold, and removed. A backup cannot replace a copy that this process has open.
- The writer takes a snapshot under the source lock and checks its checksum before touching the
  destination. This needs memory for one store's files at a time. Encrypted records keep their key.
- For the first backup, the writer flushes the staged data and metadata before publishing the
  data filename with a hard link. An interrupted first copy without that name stays out of
  directory listings and can be retried. The backup filesystem must support hard links.
- Replacing a backup and restoring a store both use the rewrite journal. The writer saves the
  previous records before copying in place so other processes can keep their mappings.
  Each store has its own journal. A bulk operation can complete for only some stores.
- If the files disagree after an interruption, `isStoreValid(id:)` and restore can recover
  the previous copy from a matching journal when the directory is writable. Restore rejects
  a copy that still fails its checksum with `.backupInvalid`.
- Restoring an open store reloads it. Its listeners receive `.wholeStore(.restoredFromBackup)`.
- A read-only store cannot be restored, and a suspended store can be neither backed up nor
  restored.

## Change listeners

```swift
let subscription = store.subscribe { batch in
  switch batch.kind {
  case .localKeys(let keys): upload(keys)
  case .externalKeys(let keys): refresh(keys)
  case .wholeStore(.closed): stopObserving()
  case .wholeStore: reloadEverything()
  }
}
subscription.cancel()
```

A listener is given one batch for each change, and a batch is one of three kinds:

- `localKeys` holds the keys one operation set or removed through this package, in this process,
  each once. An operation is one call, or everything the body of a `withExclusiveLock` does, so
  a body that writes three keys is one batch of three, delivered after all three are written.
- `externalKeys` holds the keys another process, or another copy of MMKV, set or removed. A
  multi-process store watches for external changes automatically while it has listeners—using push notifications between `mhkv` instances (Darwin notifications on
  Apple platforms and `inotify` on Linux and Android) and lock-free metadata polling (every
  250 ms by default) for other writers such as `react-native-mmkv`. Configure this with
  `MMKVConfiguration.externalChanges` (`.default`, `.notificationsOnly`,
  `.polling(every:notifications:)`, or `.manual`). The changes noticed together come as one
  batch, before the batch of any operation that noticed them.
- `wholeStore` says any key may read differently, with a reason: an external change whose keys
  the store couldn't tell (`.externalChange`), or the store being resumed, restored from a
  backup, or closed. Closing gives the last batch a listener receives.

A multi-process store tells which keys another process changed. It starts once something
subscribes to it, since telling takes a fingerprint of each value: the value itself when it is
at most seven bytes, and a 64-bit hash of it otherwise. The keys are read from what the other
process wrote to the files, so that process can run this package, react-native-mmkv, or any
other copy of MMKV.

`isExternal` says whether the change came from elsewhere, and `hasChangeCandidate(forKey:)` and
`hasChangeCandidates(underKey:)` whether a batch may have changed a key, or the keys under a
prefix: it names them, or is a whole-store batch.

A batch reads the store it came from, with `value(forKey:as:)`, `value(for:)` for any kind of
[typed key](#typed-keys), and `decode` for `Codable` values. Each read gives what the store
holds when it is made, which is what the operation wrote unless something has written since.

`subscribe(forKey:)` and `subscribe(underKey:)` give the batches that may have changed one key,
or the keys under a prefix, with their keys narrowed to those:

```swift
let subscription = store.subscribe(forKey: "token") { batch in
  if batch.value(forKey: "token", as: String.self) == nil { signOut() }
}
```

To follow one key, subscribe to it. The listener is given the current value straight away, and
again after each change:

```swift
let subscription = store.subscribe(forKey: "volume", as: Double.self) { volume in
  player.volume = volume ?? 1
}
```

`values(forKey:as:)` gives the same values as an `AsyncSequence`, which ends when its task is
cancelled. A consumer that falls behind skips to the newest value.

```swift
for await volume in store.values(forKey: "volume", as: Double.self) {
  player.volume = volume ?? 1
}

for try await settings in store.values(forKey: "settings", as: Settings.self, with: JSONDecoder()) {
  apply(settings ?? Settings())
}
```

`changes` gives the same batches as an `AsyncSequence`, the counterpart of `subscribe(_:)`. A
consumer that falls behind misses no key, but receives the batches that are waiting merged by
kind: one of local keys and one of external keys, each key once, and one whole-store batch for
each reason. A waiting whole-store batch takes the place of waiting external keys.

```swift
for await batch in store.changes {
  print("changed:", batch.kind)
}
```

A listener cannot throw, so one that decodes is given a `Result`. It carries on after a failure,
whereas the sequence ends with the error:

```swift
let subscription = store.subscribe(forKey: "settings", as: Settings.self, with: JSONDecoder()) {
  switch $0 {
  case .success(let settings): apply(settings ?? Settings())
  case .failure(let error): report(error)
  }
}
```

To follow several keys by name, pass them together. The listener is given the values by key,
read together, once for each operation that changes any of them. A key with no value is left out:

```swift
let subscription = store.subscribe(forKeys: ["width", "height"], as: Double.self) { size in
  resize(width: size["width"] ?? 0, height: size["height"] ?? 0)
}
```

The decoding form, `subscribe(forKeys:as:with:)`, gives each key a `Result` of its own.

Both can deliver the value they last delivered. They run whenever the key is written, here or
elsewhere, even with the same value, and on every whole-store change. To see
only actual changes, drop the repeats, for instance with `removeDuplicates()` from
[swift-async-algorithms](https://github.com/apple/swift-async-algorithms).

## Sharing a store with React Native

An app that links react-native-mmkv has two copies of MMKV in one process: the one React Native
links, and the one in this package, whose symbols are renamed so the two cannot collide. Each copy
maps the store's file independently, so both sides must open it in multi-process mode. A side in
single-process mode never locks the file or looks for changes, and writes are lost.

```ts
// JavaScript
export const storage = createMMKV({ id: 'mmkv.default', mode: 'multi-process' })
```

```swift
// Swift
let store = try MMKVStore(
  MMKVConfiguration(
    id: "mmkv.default",
    directory: try .reactNative(),
    mode: .multiProcess
  )
)
```

Ship the JavaScript change first, so that no installed version still opens the file in
single-process mode.

| JavaScript | Swift |
| --- | --- |
| `number` | `Double`, `Int.MMKVNumber`, or another integer stored as a number (see below) |
| `boolean` | `Bool` |
| `string` | `String` |
| `ArrayBuffer` | `[UInt8]`, `Data`, or `withBytes(forKey:)` |
| `JSON.stringify(object)` | `decode(_:forKey:)` and `encode(_:forKey:)` |
| Several keys such as `user.name` and `user.age` | `decode(_:fromKeysUnder:)` and `encode(_:intoKeysUnder:)` |

Things to know while both sides are live:

- JavaScript reads every number as a `Double`, so it cannot read a key that Swift wrote as an
  integer, and Swift reads garbage from a number when it names an integer type. An integer
  literal is an `Int`, so `store.set(5, forKey:)` is such a write. For an integer that both sides
  use, store a `Double` or an `Int.MMKVNumber`, or use a type that stores its integer as a
  number: an integer-backed enum with `integerEncoding` set to `.number`, or a type that calls
  `set(number:)` and `number(as:)`. See [Values](#values).
- Neither side learns which key the other changed. Swift receives `.external`, and JavaScript
  listeners do not fire for native writes.
- `MMKVDirectory.reactNative()` is only available on Apple platforms, and needs the `Foundation`
  trait. On Android, pass the path of `context.filesDir` to
  `MMKVDirectory.reactNative(filesDirectory:)`.
- Avoid expiring values on a shared store. The first write that expires changes the file's
  format, and react-native-mmkv has no option for it. `store.disableExpiry()` changes it back.

The [`E2E`](E2E) directory holds an Expo app that links react-native-mmkv beside a native module
built on this package, and checks on iOS and Android that both sides agree about the same files.

## App groups

A store that an app shares with its extensions lives in the app group's container.
`MMKVDirectory.appGroup(identifier:)` is the `mmkv` directory inside that container, and needs
the `Foundation` trait:

```swift
let store = try MMKVStore(
  MMKVConfiguration(
    directory: .appGroup(identifier: "group.com.example.app"),
    mode: .multiProcess
  )
)
```

The app and each extension are separate processes, so every one of them must open the store in
multi-process mode.

### Suspending a shared store

iOS terminates an app, with the code `0xDEAD10CC`, if it is suspended while it holds a lock on a
file in a container it shares with other processes. A multi-process store takes such a lock for
the length of every read and write, so a write on a background thread at the wrong moment is
enough.

`suspend()` stops a store from taking its lock. It turns new operations away, waits for the ones
already under way, and returns once nothing holds the lock. `resume()` lets operations through
again:

```swift
store.suspend()  // The app is about to stop running.
store.resume()   // The app is running again.
```

Suspend a store from outside `withExclusiveLock`. Inside it, `suspend()` returns while the lock is
still held, so call it again after the body returns to wait until nothing holds the lock.

While a store is suspended:

- Reads return `nil`, and `keys` and `count` are empty. `isSuspended` tells this apart from a
  store that has no value. The Observation framework tracks `isSuspended`, so a SwiftUI view that
  reads it is drawn again when the store is suspended or resumed. It is the only property that
  is tracked: `MMKVStore` is `Observable` so that it can be put in the SwiftUI environment, and
  its values are not observed that way.
- Writes and removals do nothing, and return `false` where they return a result.
- Throwing operations, such as `decode(_:forKey:)`, throw an `MMKVError` with the code
  `.storeIsSuspended`.
- Async sequences of a key's values produce nothing.
- `@Shared` state keeps its value and reports the error through `loadError` or `saveError`. A
  change made to the state is not saved, and is replaced by the store's value on resuming.

Resuming notifies listeners with `.external`, so sequences and shared state read the store again.
A single-process store takes no file lock, so suspending one does nothing.

With the `Foundation` trait, `MMKVSuspensionController` handles this for an app. Retain it for as
long as the stores are in use:

```swift
let suspension = MMKVSuspensionController(stores: [store], observing: .application)
```

In SwiftUI, put the modifier on a view that stays on screen:

```swift
WindowGroup {
  ContentView()
    .mmkvSuspension(store)
}
```

The controller and the modifiers take several stores at once, either listed or as any sequence:
`.mmkvSuspension(settings, session)` or `.mmkvSuspension(stores)`.

The stores stay usable in the background. Each read or write there runs inside an expiring
activity (`ProcessInfo.performExpiringActivity`), which keeps the app running until it has
released the lock. Operations that follow one another closely share one activity, which ends about
a second after the last of them, so a burst of writes asks the system once. When the app's
background time runs out, the controller suspends the stores, and it resumes them when the app
returns to the foreground. In the foreground, operations run as they always do.

Things to know:

- An operation the system will not keep the app running for is turned away, as if the store were
  suspended. This happens once the app's background time is nearly used up.
- An app launched in the background never enters the background, so the controller leaves its
  stores unprotected. Suspend them when that work is done, or drive the suspension yourself with
  `MMKVSuspensionController(stores:)` and `setActive(_:)`, or with
  `.mmkvSuspension(store, isActive:)`.
- A manual controller only suspends and resumes. It keeps nothing running.
- On macOS there is nothing to observe, so only the manual forms are available.

## File protection

On Apple's platforms a file's data protection class decides when it can be read. A store's file
is mapped into memory, and iOS ends a process that touches a mapped file the device's lock has
made unreadable. That happens to a store whose files are in the `complete` class, which is the
class of every file of an app with the data protection entitlement set to `complete`.

So each time a writable store is opened, its two files are moved to "complete until first user
authentication", as MMKV itself does on iOS and as react-native-mmkv's copy of it does to any
store the two share. That is also the class iOS gives an app's files by default, so for most
apps nothing changes.

```swift
var configuration = MMKVConfiguration(directory: directory, mode: .singleProcess)
configuration.fileProtection = .unchanged  // Leave the files' protection alone.
configuration.fileProtection = .none       // Readable before the device is first unlocked.
```

- The classes that lock a file while the device is locked are not offered, because a store
  cannot yet be unmapped before the device locks.
- A read-only store's files are left as they are.
- Only the store's files are changed, not their directory. A new store's files have the
  directory's class for the moment between being created and being opened.
- A file that cannot be given the class is logged as a warning, and the store still opens.
- Nothing happens on platforms without data protection.

## Logging and integrity failures

MMKV logs when something goes wrong with a store's files. Warnings and errors are printed to
standard error, or to logcat on Android. `MMKVLog` changes the level and the destination for
every store in the process:

```swift
MMKVLog.minimumLevel = .info  // or nil to log nothing
MMKVLog.setHandler { message in
  crashReporter.addBreadcrumb("\(message.level): \(message.text)")
}
```

A store's file can fail its integrity check after the process is killed in the middle of a
write. The store's `recovery` setting decides what becomes of the contents; to be told when it
happens, subscribe before using the stores:

```swift
let subscription = MMKVStore.subscribeToIntegrityFailures { failure in
  analytics.record("mmkv_corruption", store: failure.id.rawValue, kind: "\(failure.kind)")
}
```

Both the log handler and this listener run while MMKV holds the store's lock, so they must not
read or write a store. A failure carries the store's identifier alone, so stores with the same
identifier in different directories cannot be told apart.

### Errors

Everything this package throws of its own is an `MMKVError`, which has a `code` to tell errors
apart by and a `message` that describes what went wrong:

```swift
do {
  try directory.removeStore(id: "settings")
} catch where error.code == .storeIsOpen {
  print(error.message)  // The store "settings" in "/path/to/mmkv" is open in this process.
}
```

A later version may throw an error with a code this version does not have, so handle the codes
you expect and treat the rest alike.

## The `Foundation` trait

The library itself does not use Foundation. The `Foundation` trait, on by default, adds:

- `Data`, `URL`, `UUID`, and `Decimal` as `MMKVValue`s, and `URL` root directories. `Data` is
  stored as bytes and the others as strings, which JavaScript reads with `getString`. A `Decimal`
  can also be read from a number that JavaScript stored.
- `Date` as an `MMKVValue`, and types for dates stored as numbers. See [Dates](#dates).
- `data()`, `url()`, `uuid()`, `decimal()`, and `date()` on `MMKVValueReader`, and a `set` for each on
  `MMKVValueWriter`, for a type of your own that stores one of them.
- `JSONEncoder`, `JSONDecoder`, and the property list coders as coders for `encode` and
  `decode`, with JSON as the default when no coder is passed.
- `update(jsonForKey:as:)`, which updates a value stored as JSON in place.
- `subscribe(jsonForKey:as:)`, `subscribe(jsonForKeys:as:)` and `values(jsonForKey:as:)`, which
  follow values stored as JSON.

Turn it off with `traits: []` on the package dependency.

### Dates

A `Date` is stored as an ISO 8601 string with milliseconds, which is what JavaScript's
`toISOString()` writes and `new Date(string)` reads:

```swift
store.set(Date(), forKey: "createdAt")   // "2026-11-21T08:30:00.000Z"
let createdAt = store.value(forKey: "createdAt", as: Date.self)
```

The string keeps milliseconds, so a date read back can differ from the one stored by under a
millisecond. Reading accepts a string with or without fractional seconds, and with `Z` or an
offset such as `+02:00`.

A store holds no type information, so a date kept as a number has to say which unit the number
is in. Each unit has a type that wraps a `Date`:

| Type | Stored as | Used by |
| --- | --- | --- |
| `Date.MMKVMillisecondsSince1970` | `Double` | JavaScript's `Date.now()` and `new Date(number)` |
| `Date.MMKVSecondsSince1970` | `Double` | Upstream MMKV's Objective-C `setDate:` |
| `Date.MMKVSecondsSinceReferenceDate` | `Double` | `Date`'s own `Codable` form |

```swift
extension MMKVStore.Key<Date.MMKVMillisecondsSince1970> {
  static let lastSync: Self = "lastSync"
}

store[.lastSync] = .init(Date())
let lastSync = store[.lastSync]?.date
```

Each of them also reads a date stored as an ISO 8601 string, while a plain `Date` reads `nil`
from a number. They are `Codable` as the number alone, so a property of one of these types
chooses its form in `encode(_:intoKeysUnder:)` and in any other coder:

```swift
struct Profile: Codable {
  var createdAt: Date                             // an ISO 8601 string under "profile.createdAt"
  var lastSync: Date.MMKVMillisecondsSince1970    // a number under "profile.lastSync"
}

try store.encode(profile, intoKeysUnder: "profile")
```

A coder such as `JSONEncoder` still encodes a plain `Date` with its own date strategy.

## The `Sharing` trait

The `Sharing` trait, off by default, adds `MMKVStorageKey`, a
[swift-sharing](https://github.com/pointfreeco/swift-sharing) key that keeps `@Shared` state in
a store:

```swift
.package(
  url: "https://github.com/mhayes853/mhkv",
  branch: "main",
  traits: ["Foundation", "Sharing"]
)
```

```swift
@Shared(.mmkv("volume")) var volume = 1.0
@Shared(.mmkv("username")) var username: String?
@Shared(.mmkv("settings", encoder: JSONEncoder(), decoder: JSONDecoder()))
var settings = Settings()
```

A property with a default uses it while the store has no value for the key. An optional
property is `nil` then, and setting it to `nil` removes the key. `Codable` values need both
coders, and a coder's error or a rejected write shows up in `loadError` or `saveError`.

[Typed keys](#typed-keys) work too, and a defaulted key supplies the property's default:

```swift
@Shared(.mmkv(.username)) var username: String?  // MMKVStore.Key<String>
@Shared(.mmkv(.volume)) var volume               // MMKVStore.DefaultedKey<Double>
@Shared(.mmkv(.settings)) var settings           // MMKVStore.DefaultedCodedKey<Settings>
```

A `Codable` value can also be spread over the keys under a prefix, one key for each of its
properties, as [`encode(_:intoKeysUnder:)`](#spreading-a-value-over-keys) stores it. The state follows a
change to any of those keys:

```swift
@Shared(.mmkv(keysUnder: "profile")) var profile = Profile()  // profile.name, profile.age
```

The keys use the store in the `defaultMMKVStore` dependency unless one is passed as `store:`.
Set it once when the app launches:

```swift
prepareDependencies {
  $0.defaultMMKVStore = try! MMKVStore(
    MMKVConfiguration(directory: directory, mode: .multiProcess)
  )
}
```

Tests and previews get an empty store in a temporary directory.

Shared state follows writes made through this package as they happen. A write from JavaScript
is only seen when the store is next read or written, or when the app calls
`checkForExternalChanges()`.

swift-sharing and its dependencies use Foundation, whether or not the `Foundation` trait is on.

## The `Logging` trait

The `Logging` trait, off by default, sends MMKV's log messages to
[swift-log](https://github.com/apple/swift-log) instead of standard error or logcat:

```swift
.package(
  url: "https://github.com/mhayes853/mhkv",
  branch: "main",
  traits: ["Foundation", "Logging"]
)
```

Messages go to `Logger(label: "mhkv")`, which is made when the first one is logged, so
bootstrap your logging system before using a store. Or assign a logger of your own:

```swift
MMKVLog.logger = Logger(label: "com.example.storage")
MMKVLog.logger.logLevel = .info
```

Setting the logger, or its level, also sets `MMKVLog.minimumLevel` to match, so the second line
is all it takes to see MMKV's info messages. A handler set with `MMKVLog.setHandler` still takes
over from the logger.

On Android, swift-log's own handler writes to the console rather than to logcat. Bootstrap a
handler that writes to logcat to keep MMKV's messages there.

## The `UUIDV7` trait

The `UUIDV7` trait, off by default, makes
[swift-uuidv7](https://github.com/mhayes853/swift-uuidv7)'s `UUIDV7` an `MMKVValue`:

```swift
.package(
  url: "https://github.com/mhayes853/mhkv",
  branch: "main",
  traits: ["Foundation", "UUIDV7"]
)
```

```swift
extension MMKVStore.Key<UUIDV7> {
  static let sessionID: Self = "sessionID"
}

store[.sessionID] = UUIDV7()
```

It is stored as its string, in uppercase, which JavaScript reads with `getString`. That is the
form a Foundation `UUID` is stored in, so either type reads what the other wrote, though a
`UUIDV7` reads as `nil` when the stored UUID is of another version. The trait does not need the
`Foundation` trait.

A type of your own that stores one reads it with `uuidV7()` on `MMKVValueReader` and writes it
with `set` on `MMKVValueWriter`.

## The `Tagged` trait

The `Tagged` trait, off by default, makes
[swift-tagged](https://github.com/pointfreeco/swift-tagged)'s `Tagged` an `MMKVValue` whenever
its raw value is one:

```swift
.package(
  url: "https://github.com/mhayes853/mhkv",
  branch: "main",
  traits: ["Foundation", "Tagged"]
)
```

```swift
struct User {
  typealias ID = Tagged<User, Int>
}

extension MMKVStore.Key<User.ID> {
  static let currentUser: Self = "currentUser"
}

store[.currentUser] = 42
```

It is stored as its raw value, so the raw value's type decides the encoding, and a key reads back
as either type. An integer id that JavaScript also reads has `Int.MMKVNumber` as its raw value,
which stores a `Double`:

```swift
typealias ID = Tagged<User, Int.MMKVNumber>
```

Turning the trait on changes how `encode(_:intoKeysUnder:)` stores a `Tagged` property. Without
it, the property is stored as any `Codable` value is, so an integer follows the `numbers` option
and is a `Double` by default. With it, the property is an `MMKVValue` and is stored as itself, so
a `Tagged<User, Int>` becomes a 64-bit integer. A `Tagged<User, Int.MMKVNumber>` is a `Double`
either way. The trait does not need the `Foundation` trait.

## The C interface

Other languages can use the package through a C interface. The `MHKVC` product implements
the functions that [`mhkv.h`](swift/Sources/CMHKV/include/mhkv.h) declares, and the
header documents each of them. Starting with ABI version 4, `mhkv_store_open` returns
`MHKV_OPEN_FAILED` when the requested read-only setting conflicts with an open store.

A binding in another language uses the same interface as one library.
[`Scripts/build-c-library.sh`](Scripts/build-c-library.sh) builds it as a shared library to load
at run time, or with `--static` as a static library to link into the binding's own binary.
[`BINDINGS.md`](BINDINGS.md) says what a binding provides.

```c
#include "mhkv.h"

mhkv_configuration *configuration =
  mhkv_configuration_create("/path/to/app/files/mmkv", MHKV_MODE_SINGLE_PROCESS);
mhkv_store *store = NULL;
mhkv_status status = mhkv_store_open(configuration, &store);
mhkv_configuration_destroy(configuration);
if (status != MHKV_OK) {
  fprintf(stderr, "%s\n", mhkv_status_message(status));
  return;
}

mhkv_store_set_string(store, "username", "blob", MHKV_EXPIRY_DEFAULT);
mhkv_store_set_string(store, "otp", "123456", mhkv_expiry_after(30));

char username[64];
size_t length = 0;
if (mhkv_store_get_string(store, "username", username, sizeof username, &length)
    && length < sizeof username) {
  printf("%s\n", username);
}
mhkv_store_destroy(store);
```

A string, a run of bytes, or a list of strings is copied into a buffer the caller owns, so the
interface allocates nothing that a binding has to free. Each such function reports the size of
the value, and copies nothing when the buffer is too small, which is the cue to read again with
a larger one. Bytes and strings go from the store's file to the buffer in a single copy.

```c
size_t count = 0;
if (mhkv_store_get_bytes(store, "avatar", buffer, capacity, &count) && count > capacity) {
  buffer = realloc(buffer, count);
  capacity = count;
  mhkv_store_get_bytes(store, "avatar", buffer, capacity, &count);
}
```

The interface covers what a binding builds on: configurations, the stored value types, keys and
removal, exclusive access, change listeners, suspension, closing, maintenance, backups, store
directories, logging, and integrity failures. Typed keys, `Codable` values, async sequences, and the traits
are left to each language to build in its own idiom.

- Strings are NUL-terminated UTF-8, and bytes are a pointer and a count. A list of strings is
  its strings end to end, each with its terminator, and a size in bytes.
- A function that can fail returns a `mhkv_status`, which `mhkv_status_message`
  describes.
- A handle is released with the function that matches the one that made it.
- A callback takes a context pointer, and an optional function that releases the context once
  the callback can no longer be called.
- A change listener is given a `mhkv_change_batch` for each operation that changes the
  store: the keys the operation wrote or removed, and whether the change came from outside. The
  batch is lent for the length of the call, and the values are read from the store.

The interface is written with `@c` and `@implementation`, so the compiler checks every function
against the header. `Scripts/check-c-interface.sh` checks the other direction, that everything
the header declares is implemented.

## WebAssembly

The package builds for WebAssembly with the
[Swift SDKs for WASI](https://www.swift.org/documentation/articles/wasm-getting-started.html). The
API is the same, and a store's files have the same format as everywhere else, except that they are
a multiple of 64 KB rather than of the usual page size.

```sh
swift build --swift-sdk swift-6.3.3-RELEASE_wasm --target MHKV
```

- WASI cannot map a file into memory, so a store keeps a copy of its file in memory. Each write
  goes to the file before the call returns, and writes only the bytes that changed: the data
  first, then the metadata that describes it. A process that stops in between loses the last write
  at most. As elsewhere, `sync()` is what makes a write survive a power loss.
- `.multiProcess` is unavailable, because WASI has no file locks. Using it does not compile, and in
  the C interface `mhkv_store_open` returns `MHKV_INVALID_ARGUMENT` for `MHKV_MODE_MULTI_PROCESS`.
  Only one instance of a module may have a store open.
- `.opportunistic` compaction needs a background thread. Without one, which is how the Swift SDK
  builds, the store compacts when a write runs out of room, as `.onDemand` does.
- Every call is synchronous, so the host's file system has to be as well. In a browser that means
  a worker: see [`Examples/Browser`](Examples/Browser), which keeps a store in the origin private
  file system. One tab at a time can have it open there, and on the main thread a store can only be
  kept in memory.
- Every trait works. `Sharing` also needs `-Xcc -D_WASI_EMULATED_SIGNAL -Xcc
  -D_WASI_EMULATED_MMAN` on the command line, for a dependency of swift-sharing that imports
  Foundation's C headers.

`Scripts/test-wasm.sh swift-6.3.3-RELEASE_wasm` runs the tests under
[Wasmtime](https://wasmtime.dev). Tests that need a file lock or another thread are skipped.

## Platforms

| Platform | Status |
| --- | --- |
| macOS, iOS simulator | Built and tested |
| iOS, tvOS, watchOS, visionOS devices | Built |
| Android (arm64, x86_64) | Built |
| Linux | Expected to work, not yet built or tested |
| WebAssembly (WASI) | Built and tested, under Wasmtime and in Chromium |

## Known gaps

- File protection is tested by reading the class of a store's files back, on macOS and the iOS
  simulator. What a locked device does with those files has not been checked on one.

## MMKV's C++ core

The library links no C++. `Reference/` is a package of its own that holds an unmodified copy of
MMKV's `Core` directory (v2.4.3), under MMKV's BSD 3-Clause license, which the library is held
to:

```sh
swift test --package-path Reference          # the library against the C++ core
cd Benchmarks && swift package benchmark     # and timed against it
```

See [`Reference/README.md`](Reference/README.md) for what its tests cover, how to update the
copy, and how to write the fixture files the library's own tests read. How the library came to
replace the C++ core, and where it differs from it on purpose, is in
[`Docs/swift-core-migration.md`](Docs/swift-core-migration.md).
