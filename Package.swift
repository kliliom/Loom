// swift-tools-version: 6.0

import CompilerPluginSupport
import Foundation
import PackageDescription

let package = Package(
  name: "Loom",
  platforms: [
    .iOS(.v17),
    .macCatalyst(.v17),
    .macOS(.v14),
    .tvOS(.v17),
    .visionOS(.v1),
    .watchOS(.v10),
  ],
  products: [
    .library(name: "Loom", targets: ["Loom"]),
    .library(name: "LoomTesting", targets: ["LoomTesting"]),
  ],
  dependencies: [
    // A path dependency during development; a version requirement once LoomCore 1.1.0 is tagged.
    .package(path: "../LoomCore"),
    .package(url: "https://github.com/swiftlang/swift-syntax.git", from: "600.0.0"),
  ],
  targets: [
    .macro(
      name: "LoomMacros",
      dependencies: [
        .product(name: "SwiftSyntax", package: "swift-syntax"),
        .product(name: "SwiftSyntaxBuilder", package: "swift-syntax"),
        .product(name: "SwiftSyntaxMacros", package: "swift-syntax"),
        .product(name: "SwiftDiagnostics", package: "swift-syntax"),
        .product(name: "SwiftCompilerPlugin", package: "swift-syntax"),
      ]
    ),
    .target(
      name: "Loom",
      dependencies: [
        .product(name: "LoomCore", package: "LoomCore"),
        "LoomMacros",
      ]
    ),
    .target(name: "LoomTesting", dependencies: ["Loom"]),
    // The behavioural suites over the hand-written expansions of `Tests/LoomTests/Fixtures`.
    .testTarget(name: "LoomTests", dependencies: ["Loom", "LoomTesting"], exclude: ["Macro"]),
    // The same suites (symbolic links in `Shared`) over the same models declared with the real macros.
    .testTarget(
      name: "LoomMacroIntegrationTests",
      dependencies: ["Loom", "LoomTesting"],
      path: "Tests/LoomTests/Macro"
    ),
    // The schema, migrator and database-facade suites (`09` §11, `10` §11), over models declared with the
    // real macros (symbolic links in `Models`).
    .testTarget(name: "LoomDatabaseTests", dependencies: ["Loom", "LoomTesting"]),
    // Models in a module that declares types named like the library's (`01` §6.8 rule 3).
    .testTarget(name: "LoomMacroShadowTests", dependencies: ["Loom"]),
    .testTarget(
      name: "LoomMacrosTests",
      dependencies: [
        "LoomMacros",
        .product(name: "SwiftSyntaxMacrosTestSupport", package: "swift-syntax"),
      ]
    ),
  ]
)

// The DocC plugin is only needed when generating documentation (the docs workflow sets BUILDING_DOCC);
// consumers of the library do not resolve it.
if ProcessInfo.processInfo.environment["BUILDING_DOCC"] != nil {
  package.dependencies.append(
    .package(url: "https://github.com/apple/swift-docc-plugin", from: "1.4.3")
  )
}
