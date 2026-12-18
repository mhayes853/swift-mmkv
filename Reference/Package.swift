// swift-tools-version: 6.3

import PackageDescription

// MMKV's own C++ core, vendored unmodified, which the library was a wrapper of until its Swift
// core replaced it. It stays here as the reference the library is held to: the tests in this
// package run both on the same files, and the benchmarks in `../Benchmarks` time both. Nothing
// here is part of the library, which does not depend on this package. See README.md.

// The core's global symbols, and its namespaces, are renamed with the preprocessor, which dates
// from when the core was linked into apps beside the copy of MMKV that react-native-mmkv links.
// The assembly wrapper beside the core spells the renamed names out, so the list stays.
let renamedCoreSymbols = [
  "mmkv",
  "openssl",
  "MMKV",
  "MMKVConfig",
  "_MMKVLogWithLevel",
  "g_currentLogLevel",
  "g_handler",
  "g_instanceDic",
  "g_instanceLock",
  "g_realRootDir",
  "g_rootDir",
  "t_status",
  "ashmemMMKVPathWithID",
  "crcPathWithPath",
  "filename",
  "getFileModifyTimeInMS",
  "legacyMmapedKVKey",
  "mappedKVPathWithID",
  "mmapedKVKey",
  "onMMKVCRCCheckFail",
  "onMMKVFileLengthError",
  "tryMigrateLegacyMMKVFile",
  "openssl_aes_arm_decrypt",
  "openssl_aes_arm_encrypt",
  "openssl_aes_arm_set_decrypt_key",
  "openssl_aes_arm_set_encrypt_key"
]

let applePlatforms: [Platform] = [.macOS, .iOS, .tvOS, .watchOS, .visionOS, .macCatalyst]

let coreDefines: [CSetting] =
  renamedCoreSymbols.map { .define($0, to: "swiftmmkv_\($0)") } + [
    // On Apple platforms the core defaults to an Objective-C++ build that needs Foundation and
    // manual reference counting. Its POSIX build is plain C++ and reads the same files.
    .define("FORCE_POSIX", .when(platforms: applePlatforms)),
    // The core's debug assertions abort on something its release build handles: in multi-process
    // mode, reloading a file that another instance grew before this one first read it. That is
    // routine when sharing a store, so the assertions are off in every configuration.
    .define("NDEBUG")
  ]

// The core, and a C interface over it (`CMMKVReference.h`).
let coreTarget: Target = .target(
  name: "CMMKVReference",
  exclude: [
    "mmkv/LICENSE.TXT",
    "mmkv.version",
    // Assembled through `SwiftMMKVAESv8.S`, which enables the instructions it uses.
    "mmkv/aes/openssl/openssl_aesv8-armx.S"
  ],
  cSettings: coreDefines + [.headerSearchPath("mmkv"), .headerSearchPath(".")],
  linkerSettings: [
    .linkedLibrary("z"),
    .linkedLibrary("log", .when(platforms: [.android]))
  ]
)

let package = Package(
  name: "swift-mmkv-reference",
  platforms: [
    .macOS(.v13),
    .iOS(.v16),
    .tvOS(.v16),
    .watchOS(.v9),
    .visionOS(.v1)
  ],
  products: [
    .library(name: "MMKVReference", targets: ["MMKVReference"])
  ],
  dependencies: [
    .package(name: "swift-mmkv", path: "..")
  ],
  targets: [
    coreTarget,
    // `ReferenceStore`, a store of the C++ core.
    .target(name: "MMKVReference", dependencies: ["CMMKVReference"]),
    // Writes the store files the library's tests read to check it against the format, without
    // building the core. See README.md.
    .executableTarget(name: "GenerateFixtures", dependencies: ["MMKVReference"]),
    .testTarget(
      name: "MMKVReferenceTests",
      dependencies: ["MMKVReference", .product(name: "SwiftMMKV", package: "swift-mmkv")]
    )
  ],
  swiftLanguageModes: [.v6],
  cxxLanguageStandard: .cxx20
)
