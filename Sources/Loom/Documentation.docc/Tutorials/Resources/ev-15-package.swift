// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "Catalogue",
  platforms: [.macOS(.v14)],
  dependencies: [
    .package(url: "https://github.com/kliliom/Loom.git", from: "1.0.0")
  ],
  targets: [
    .executableTarget(
      name: "Catalogue",
      dependencies: [.product(name: "Loom", package: "Loom")]
    ),
    .testTarget(
      name: "CatalogueTests",
      dependencies: [
        "Catalogue",
        .product(name: "LoomTesting", package: "Loom"),
      ]
    ),
  ]
)
