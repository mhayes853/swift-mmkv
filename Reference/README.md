# Reference

MMKV's own C++ core, and what holds the library to it.

The library in this repository used to be a wrapper around this core. It is now written in
Swift and links no C++, but MMKV's files and the way processes share them are fixed by MMKV: an
app that also links [react-native-mmkv](https://github.com/mrousavy/react-native-mmkv) has the
C++ core working on the same files, in the same process, at the same time. So the core stays
here, in a package of its own that the library does not depend on, as the thing the library
must agree with.

| | |
| --- | --- |
| `Sources/CMMKVReference/mmkv` | An unmodified copy of MMKV's `Core` directory, v2.4.3 (`mmkv.version`), under MMKV's BSD 3-Clause license (`LICENSE.TXT` there) |
| `Sources/CMMKVReference` | A C interface to the core, `CMMKVReference.h`, and the assembly file that builds the core's ARM AES with the flags it needs |
| `Sources/MMKVReference` | `ReferenceStore`, a Swift wrapper around that interface that adds nothing to the core |
| `Sources/GenerateFixtures` | Writes the store files the library's own tests read |
| `Tests/MMKVReferenceTests` | The library against the core |
| `Scripts/vendor-mmkv.sh` | Updates the copy of the core |

## Tests

```sh
swift test --package-path Reference
```

Each test uses both: the core through `ReferenceStore`, and the library through its public API.

- **The same operations give the same results.** Seeded random sequences of writes, removals,
  clears, and trims are applied to a store of each, under random configurations. After every
  step both must have returned the same and hold what a model says they should.
- **Each reads the files the other wrote**, plain and encrypted, large enough to span several
  decryption windows, after appends, and after re-encrypting through every transition.
- **Both share one file in multi-process mode**, with random writers, with concurrent writers
  on several threads, and with one shrinking the file under the other. Each must notice the
  other's writes, and the library must tell which keys the core changed.
- **Both take the same lock**, so that one holding it keeps the other out.
- **Both name a store's files the same way**, and agree on whether a store exists and on what
  removing one deletes.

The files are not compared byte for byte. The library writes some records elsewhere than the
core does, to keep a store readable when a process stops part way through a rewrite.
[`Docs/swift-core-migration.md`](../Docs/swift-core-migration.md) lists where it differs and
why.

## Fixtures

The library's own tests check that it reads MMKV's format against files the core wrote, which
are checked in at `swift/Tests/SwiftMMKVCoreTests/Fixtures`, so that those tests build no C++. To
write them again, after updating the core:

```sh
swift run --package-path Reference GenerateFixtures swift/Tests/SwiftMMKVCoreTests/Fixtures
```

`Sources/GenerateFixtures/main.swift` says what each fixture holds. Keep it in step with
`StoreFileTests` in `swift/Tests/SwiftMMKVCoreTests/FormatTests.swift`, which says what it expects of
each.

## Benchmarks

`../Benchmarks` times the library against the core, and measures the memory of both. See its
README.

## Updating the core

```sh
Reference/Scripts/vendor-mmkv.sh v2.4.3
swift test --package-path Reference
swift run --package-path Reference GenerateFixtures swift/Tests/SwiftMMKVCoreTests/Fixtures
swift test
```

The copy is unmodified. Everything this package changes about it is done from `Package.swift`
and the files beside `mmkv/`. A newer core changes nothing about the library by itself: read
what changed upstream, and port what the library should follow by hand. The C code the library
does share with MMKV, its AES, MD5, and CRC-32, is in `swift/Sources/CSwiftMMKVCrypto` of the main
package, ported once, and is not updated by the script.

`Package.swift` renames the core's global symbols with the preprocessor (`renamedCoreSymbols`).
That dates from when the core was linked into apps beside react-native-mmkv's copy. Nothing
here is linked into an app any more, but the assembly wrapper spells the renamed names out, so
the list stays. A new version of the core that adds an ARM AES routine needs its name added to
both.
