// swift-tools-version: 6.3

import PackageDescription

let package = Package(
  name: "BrowserExample",
  platforms: [.macOS(.v13)],
  dependencies: [
    // Without Foundation, which would make the module several times larger.
    .package(name: "mhkv", path: "../..", traits: [])
  ],
  targets: [
    .executableTarget(
      name: "BrowserExample",
      dependencies: [.product(name: "MHKV", package: "mhkv")],
      swiftSettings: [
        // Swift takes a lone file for a script, whose globals only `main` sets up, and nothing calls
        // `main` here.
        .unsafeFlags(["-parse-as-library"])
      ],
      linkerSettings: [
        // The worker calls the module's functions for as long as the page is open, so the module is
        // one that is initialized once, rather than a program that runs and exits.
        .unsafeFlags(["-Xclang-linker", "-mexec-model=reactor"])
      ]
    )
  ]
)
