// swift-tools-version: 6.3

import PackageDescription

// Every platform but WASI. A setting can name the platforms it is for, but not those it is not for.
let zlibPlatforms: [Platform] = [
  .macOS, .macCatalyst, .iOS, .tvOS, .watchOS, .visionOS, .driverKit, .linux, .android, .windows,
  .openbsd
]

// What the library needs of C: AES, CFB-128, and MD5, ported from the OpenSSL-derived code MMKV
// ships, MMKV's CRC-32, and a lock and atomic integers. React Native apps link their own copy of
// MMKV through react-native-mmkv, and the library has to be able to sit beside it, so every
// symbol here is prefixed in source. `Scripts/check-symbols.sh` fails if one is not. See its
// README.md.
let cryptoTarget: Target = .target(
  name: "CMHKVCrypto",
  path: "swift/Sources/CMHKVCrypto",
  exclude: ["LICENSE.TXT", "README.md"],
  linkerSettings: [
    // For `crc32`, where the CPU has no instructions for it. WASI has no zlib.
    .linkedLibrary("z", .when(platforms: zlibPlatforms)),
    // For the system log, where messages without a handler go.
    .linkedLibrary("log", .when(platforms: [.android]))
  ]
)

let libraryTarget: Target = .target(
  name: "MHKV",
  dependencies: [
    "CMHKVCrypto",
    .target(name: "_MHKVFoundation", condition: .when(traits: ["Foundation"])),
    .product(name: "Sharing", package: "swift-sharing", condition: .when(traits: ["Sharing"])),
    .product(
      name: "Dependencies",
      package: "swift-dependencies",
      condition: .when(traits: ["Sharing"])
    ),
    .product(name: "Logging", package: "swift-log", condition: .when(traits: ["Logging"])),
    .product(name: "UUIDV7", package: "swift-uuidv7", condition: .when(traits: ["UUIDV7"])),
    .product(name: "Tagged", package: "swift-tagged", condition: .when(traits: ["Tagged"]))
  ],
  path: "swift/Sources/MHKV",
  swiftSettings: [
    .enableExperimentalFeature("Lifetimes"),
    .define("Foundation", .when(traits: ["Foundation"])),
    .define("Sharing", .when(traits: ["Sharing"])),
    .define("Logging", .when(traits: ["Logging"])),
    .define("UUIDV7", .when(traits: ["UUIDV7"])),
    .define("Tagged", .when(traits: ["Tagged"]))
  ]
)

// Imports FoundationEssentials where the toolchain has it, and all of Foundation elsewhere, so the
// `Foundation` trait never links more than the package uses.
let foundationTarget: Target = .target(
  name: "_MHKVFoundation",
  path: "swift/Sources/_MHKVFoundation"
)

// The header of the package's C interface, which other languages bind to. It is a target of its
// own because the Swift that implements it has to import it.
let cInterfaceHeaderTarget: Target = .target(
  name: "CMHKV",
  path: "swift/Sources/CMHKV"
)

// Implements `mhkv.h` with `@c @implementation`, so the compiler checks every function here
// against its declaration in the header.
let cInterfaceTarget: Target = .target(
  name: "MHKVC",
  dependencies: ["CMHKV", "MHKV"],
  path: "swift/Sources/MHKVC"
)

let testTarget: Target = .testTarget(
  name: "MHKVTests",
  dependencies: [
    "MHKV",
    "CMHKV",
    "MHKVC",
    .target(name: "_MHKVFoundation", condition: .when(traits: ["Foundation"])),
    .product(name: "Sharing", package: "swift-sharing", condition: .when(traits: ["Sharing"])),
    .product(
      name: "Dependencies",
      package: "swift-dependencies",
      condition: .when(traits: ["Sharing"])
    ),
    .product(name: "Logging", package: "swift-log", condition: .when(traits: ["Logging"])),
    .product(name: "UUIDV7", package: "swift-uuidv7", condition: .when(traits: ["UUIDV7"])),
    .product(name: "Tagged", package: "swift-tagged", condition: .when(traits: ["Tagged"]))
  ],
  path: "swift/Tests/MHKVTests",
  exclude: ["Upstream/MANIFEST.md"],
  swiftSettings: [
    .enableExperimentalFeature("Lifetimes"),
    .define("Foundation", .when(traits: ["Foundation"])),
    .define("Sharing", .when(traits: ["Sharing"])),
    .define("Logging", .when(traits: ["Logging"])),
    .define("UUIDV7", .when(traits: ["UUIDV7"])),
    .define("Tagged", .when(traits: ["Tagged"]))
  ]
)

// Tests of the library's internals under `swift/Sources/MHKV/Core`: the files, their format,
// and the locks that share them with other processes. `Fixtures` holds stores written by MMKV's
// C++ core, which `Reference/Sources/GenerateFixtures` writes.
let coreTestTarget: Target = .testTarget(
  name: "MHKVCoreTests",
  dependencies: ["CMHKVCrypto", "MHKV"],
  path: "swift/Tests/MHKVCoreTests",
  resources: [.copy("Fixtures")],
  swiftSettings: [.enableExperimentalFeature("Lifetimes")]
)

let package = Package(
  name: "mhkv",
  platforms: [
    .macOS(.v13),
    .iOS(.v16),
    .tvOS(.v16),
    .watchOS(.v9),
    .visionOS(.v1)
  ],
  products: [
    .library(name: "MHKV", targets: ["MHKV"]),
    .library(name: "MHKVC", targets: ["MHKVC"]),
    // The same interface as libraries of a fixed kind, for a binding in another language:
    // shared to load at run time, and static to link into the binding's own binary.
    // Scripts/build-c-library.sh builds either.
    .library(name: "MHKVCDynamic", type: .dynamic, targets: ["MHKVC"]),
    .library(name: "MHKVCStatic", type: .static, targets: ["MHKVC"])
  ],
  traits: [
    .default(enabledTraits: ["Foundation"]),
    .trait(
      name: "Foundation",
      description:
        "Adds `Data`, `URL`, `Date`, and the JSON and property list coders, using FoundationEssentials "
        + "where the toolchain provides it."
    ),
    .trait(
      name: "Sharing",
      description:
        "Adds `MMKVStorageKey`, a swift-sharing key that keeps `@Shared` state in a store. "
        + "swift-sharing uses Foundation."
    ),
    .trait(
      name: "Logging",
      description:
        "Sends MMKV's log messages to swift-log, and adds `MMKVLog.logger` to choose the logger."
    ),
    .trait(
      name: "UUIDV7",
      description:
        "Adds swift-uuidv7's `UUIDV7` as an `MMKVValue`, stored as its string. It does not need "
        + "the `Foundation` trait."
    ),
    .trait(
      name: "Tagged",
      description:
        "Adds swift-tagged's `Tagged` as an `MMKVValue`, stored as its raw value. It does not "
        + "need the `Foundation` trait."
    )
  ],
  dependencies: [
    .package(url: "https://github.com/pointfreeco/swift-sharing", from: "2.0.0"),
    .package(url: "https://github.com/pointfreeco/swift-dependencies", from: "1.5.1"),
    .package(url: "https://github.com/apple/swift-log", from: "1.11.0"),
    .package(url: "https://github.com/mhayes853/swift-uuidv7", from: "0.6.2"),
    .package(url: "https://github.com/pointfreeco/swift-tagged", from: "0.10.0")
  ],
  targets: [
    cryptoTarget,
    foundationTarget,
    libraryTarget,
    cInterfaceHeaderTarget,
    cInterfaceTarget,
    testTarget,
    coreTestTarget
  ],
  swiftLanguageModes: [.v6]
)
