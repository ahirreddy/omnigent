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

let mainActorSwiftSettings = strictSwiftSettings + [.defaultIsolation(MainActor.self)]

// The app assembly: thin adapters from the core-backed stores (`OmnigentStores`,
// `OmnigentTerminalStores`) to the components' view state (`OmnigentUIComponents`,
// `OmnigentAuthUI`, `OmnigentWorkspaceUI`, `OmnigentTerminalUI`), the sign-in flow controller,
// and the connected screen both apps show, and deep-link routing. The components stay free of the Rust core;
// everything that knows both sides lives here. The macOS-only desktop bridges (notifications,
// Dock badge, menu bar) build only for macOS.
let package = Package(
  name: "OmnigentAppUI",
  platforms: [.iOS("26.0"), .macOS("26.0")],
  products: [
    .library(name: "OmnigentAppUI", targets: ["OmnigentAppUI"]),
    // Browser tabs over OmnigentBrowser, for the apps that ship a browser.
    .library(name: "OmnigentAppBrowser", targets: ["OmnigentAppBrowser"]),
  ],
  dependencies: [
    .package(path: "../OmnigentViewTesting"),
    .package(path: "../OmnigentStores"),
    .package(path: "../OmnigentServices"),
    .package(path: "../OmnigentCoreFFI"),
    .package(path: "../OmnigentUI"),
    .package(path: "../OmnigentAuthUI"),
    .package(path: "../OmnigentWorkspaceUI"),
    .package(path: "../OmnigentDesktop"),
    .package(path: "../OmnigentTerminalUI"),
    .package(path: "../OmnigentTerminalStores"),
    .package(path: "../OmnigentTestSupport"),
    .package(path: "../OmnigentRemoteBrowser"),
    .package(path: "../OmnigentBrowser"),
    .package(path: "../OmnigentPlatform"),
  ],
  targets: [
    .target(
      name: "OmnigentAppUI",
      dependencies: [
        .product(name: "OmnigentStores", package: "OmnigentStores"),
        .product(name: "OmnigentServices", package: "OmnigentServices"),
        .product(name: "OmnigentCoreFFI", package: "OmnigentCoreFFI"),
        .product(name: "OmnigentUIComponents", package: "OmnigentUI"),
        .product(name: "OmnigentAuthUI", package: "OmnigentAuthUI"),
        .product(name: "OmnigentWorkspaceUI", package: "OmnigentWorkspaceUI"),
        .product(name: "OmnigentTerminalUI", package: "OmnigentTerminalUI"),
        .product(name: "OmnigentTerminalStores", package: "OmnigentTerminalStores"),
        .product(name: "OmnigentRemoteBrowser", package: "OmnigentRemoteBrowser"),
        .product(name: "OmnigentDeepLinks", package: "OmnigentDesktop"),
        .product(name: "OmnigentPlatform", package: "OmnigentPlatform"),
        .product(
          name: "OmnigentDesktop", package: "OmnigentDesktop",
          condition: .when(platforms: [.macOS])),
      ],
      swiftSettings: mainActorSwiftSettings
    ),
    .target(
      name: "OmnigentAppBrowser",
      dependencies: [
        .product(name: "OmnigentTerminalUI", package: "OmnigentTerminalUI"),
        .product(name: "OmnigentPlatform", package: "OmnigentPlatform"),
        "OmnigentAppUI",
        .product(name: "OmnigentBrowser", package: "OmnigentBrowser"),
        .product(name: "OmnigentStores", package: "OmnigentStores"),
        .product(name: "OmnigentUIComponents", package: "OmnigentUI"),
      ],
      swiftSettings: mainActorSwiftSettings
    ),
    .testTarget(
      name: "OmnigentAppUITests",
      dependencies: [
        .product(name: "OmnigentPlatform", package: "OmnigentPlatform"),
        .product(name: "OmnigentViewTesting", package: "OmnigentViewTesting"),
        .product(name: "OmnigentViewTextReading", package: "OmnigentViewTesting"),
        "OmnigentAppUI",
        .product(name: "OmnigentStores", package: "OmnigentStores"),
        .product(name: "OmnigentCoreFFI", package: "OmnigentCoreFFI"),
        .product(name: "OmnigentUIComponents", package: "OmnigentUI"),
        .product(name: "OmnigentAuthUI", package: "OmnigentAuthUI"),
        .product(name: "OmnigentServices", package: "OmnigentServices"),
        .product(name: "OmnigentTestSupport", package: "OmnigentTestSupport"),
        .product(name: "OmnigentRemoteBrowser", package: "OmnigentRemoteBrowser"),
        .product(name: "OmnigentDeepLinks", package: "OmnigentDesktop"),
      ],
      swiftSettings: mainActorSwiftSettings
    ),
    .testTarget(
      name: "OmnigentAppBrowserTests",
      dependencies: [
        .product(name: "OmnigentPlatform", package: "OmnigentPlatform"),
        .product(name: "OmnigentViewTesting", package: "OmnigentViewTesting"),
        .product(name: "OmnigentViewTextReading", package: "OmnigentViewTesting"),
        "OmnigentAppBrowser",
        "OmnigentAppUI",
        .product(name: "OmnigentBrowser", package: "OmnigentBrowser"),
        .product(name: "OmnigentStores", package: "OmnigentStores"),
        .product(name: "OmnigentUIComponents", package: "OmnigentUI"),
      ],
      swiftSettings: mainActorSwiftSettings
    ),
  ],
  swiftLanguageModes: [.v6]
)
