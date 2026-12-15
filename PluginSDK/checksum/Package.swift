// swift-tools-version: 5.9
import PackageDescription

let package = Package(
  name: "checksum",
  platforms: [.macOS(.v13)],
  targets: [
    .executableTarget(name: "checksum", path: "Sources/checksum")
  ]
)
