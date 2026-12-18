# Swift

The Swift implementation of `swift-mmkv` — both the core library (`SwiftMMKV`) and the C interface
(`CSwiftMMKV` / `SwiftMMKVC`) that the other language bindings in this repository build against.

[`Package.swift`](../Package.swift) stays at the repository root because Swift Package Manager
requires the package manifest at the root for URL dependencies, with each target's `path` pointing
into this directory.

## Layout

| Directory | Contents |
| --- | --- |
| [`Sources/SwiftMMKV`](Sources/SwiftMMKV) | The Swift library and core (`StoreInstance`, format, locking, change tracking, traits) |
| [`Sources/CSwiftMMKVCrypto`](Sources/CSwiftMMKVCrypto) | Prefixed C primitives for AES, CFB-128, MD5, CRC-32, recursive lock, and atomics |
| [`Sources/_SwiftMMKVFoundation`](Sources/_SwiftMMKVFoundation) | Thin shim importing `FoundationEssentials` where available |
| [`Sources/CSwiftMMKV`](Sources/CSwiftMMKV) | The public C header ([`swiftmmkv.h`](Sources/CSwiftMMKV/include/swiftmmkv.h)) |
| [`Sources/SwiftMMKVC`](Sources/SwiftMMKVC) | `@c @implementation` bridge implementing `swiftmmkv.h` |
| [`Tests/SwiftMMKVTests`](Tests/SwiftMMKVTests) | Public API, trait, C interface, and upstream compatibility tests |
| [`Tests/SwiftMMKVCoreTests`](Tests/SwiftMMKVCoreTests) | Core internals, durability, rewrite journal, and golden format fixture tests |

## Documentation & testing

For installation, usage, traits, and API documentation, see the root [`README.md`](../README.md).

Run the test suite from the repository root:

```sh
swift test
swift test --disable-default-traits
swift test --traits Foundation,Logging,Sharing,UUIDV7,Tagged
```
