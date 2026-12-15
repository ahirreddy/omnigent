// swift-tools-version: 6.2
import PackageDescription

/// Mirrors `Omnigent.strictBase` in Tuist/ProjectDescriptionHelpers.
let strictSwiftSettings: [SwiftSetting] = [
  .treatAllWarnings(as: .error),
  .strictMemorySafety(),
  .enableUpcomingFeature("ExistentialAny"),
  .enableUpcomingFeature("InternalImportsByDefault"),
  .enableUpcomingFeature("MemberImportVisibility"),
  .enableUpcomingFeature("InferIsolatedConformances"),
  .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
]

let package = Package(
  name: "OmnigentViewTesting",
  platforms: [.iOS("26.0"), .macOS("26.0")],
  products: [
    .library(name: "OmnigentViewTesting", targets: ["OmnigentViewTesting"]),
    .library(name: "OmnigentViewTextReading", targets: ["OmnigentViewTextReading"]),
  ],
  targets: [
    .target(
      name: "OmnigentViewTesting",
      dependencies: ["OmnigentViewTestingBootstrap"],
      swiftSettings: strictSwiftSettings
    ),
    // Guards the test runner's run loop from the moment a test bundle loads.
    .target(name: "OmnigentViewTestingBootstrap"),
    .target(
      name: "OmnigentViewTextReading",
      dependencies: ["OmnigentViewTesting"],
      swiftSettings: strictSwiftSettings
    ),
    .testTarget(
      name: "OmnigentViewTestingTests",
      dependencies: ["OmnigentViewTesting"],
      swiftSettings: strictSwiftSettings
    ),
    .testTarget(
      name: "OmnigentViewTextReadingTests",
      dependencies: ["OmnigentViewTesting", "OmnigentViewTextReading"],
      swiftSettings: strictSwiftSettings
    ),
  ],
  swiftLanguageModes: [.v6]
)
