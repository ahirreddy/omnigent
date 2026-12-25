import Foundation
import ObjectiveC
import OmnigentAppUI
import OmnigentDesktop
import UserNotifications
import os

enum TestHost {
  static func isHosting(environment: [String: String], hasXCTest: Bool) -> Bool {
    hasXCTest
      && ["XCTestConfigurationFilePath", "XCTestBundlePath", "XCTestSessionIdentifier"].contains {
        environment[$0] != nil
      }
  }
  enum IsolationError: Error, Equatable, CustomStringConvertible {
    case defaultsUnavailable(suite: String)
    case standardDefaultsNotReplaced
    case notificationsNotReplaced(method: String)
    case directoryUnavailable(path: String, reason: String)
    var description: String {
      switch self {
      case .defaultsUnavailable(let suite):
        "The test host has no private preferences: \(suite) is not usable."
      case .standardDefaultsNotReplaced: "The test host could not replace UserDefaults.standard."
      case .notificationsNotReplaced(let method):
        "The test host could not silence UNUserNotificationCenter's \(method)."
      case .directoryUnavailable(let path, let reason):
        "The test host has no private directory at \(path): \(reason)"
      }
    }
  }
  struct Isolation {
    let (defaults, root): (UserDefaults, URL)
    var browserDirectory: URL { root.appending(path: "Browser", directoryHint: .isDirectory) }
    init(suite: String, root: URL, bundleIdentifier: String? = Bundle.main.bundleIdentifier)
      throws(IsolationError)
    {
      guard suite != bundleIdentifier, let def = UserDefaults(suiteName: suite) else {
        throw .defaultsUnavailable(suite: suite)
      }
      def.removePersistentDomain(forName: suite)
      do {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      } catch { throw .directoryUnavailable(path: root.path, reason: error.localizedDescription) }
      (defaults, self.root) = (def, root)
      def.set(root.appending(path: "Tabs").path, forKey: AppServices.tabsDirectoryKey)
    }
    static func forHostProcess() throws(IsolationError) -> Self {
      try Self(
        suite: "ai.omnigent.test-host",
        root: FileManager.default.temporaryDirectory.appending(
          path: "omnigent-test-host-\(ProcessInfo.processInfo.processIdentifier)",
          directoryHint: .isDirectory))
    }
    func replaceStandardDefaults(selector: Selector = #selector(getter: UserDefaults.standard))
      throws(IsolationError)
    {
      guard let method = unsafe class_getClassMethod(UserDefaults.self, selector) else {
        throw .standardDefaultsNotReplaced
      }
      nonisolated(unsafe) let def = defaults
      let std: @convention(block) (AnyObject) -> UserDefaults = { _ in unsafe def }
      unsafe method_setImplementation(method, imp_implementationWithBlock(std))
    }
    func makeDesktop(
      managedDomains: [String] = [],
      localServerCapability: LocalServerCapability = .unavailable(
        .disabled("This process hosts unit tests."))
    ) -> DesktopController {
      var deps = LocalServerManager.Dependencies.live(
        records: LocalServerRecordStore(
          directory: root.appending(path: "LocalServer", directoryHint: .isDirectory)))
      (deps.environment, deps.homeDirectory) = ([:], root)
      let desktop = DesktopController(
        defaults: defaults, managedDomains: managedDomains,
        localServerCapability: localServerCapability, localServerDependencies: deps)
      desktop.localServerPreferences.showsMenuBarExtra = false
      desktop.notifications.preferencesProvider = {
        NotificationPreferences(turnEnded: false, elicitations: false, runnerOffline: false)
      }
      return desktop
    }
    func makeServices(
      desktop: DesktopController, flushDrafts: @escaping () -> Void = {},
      notificationPermission: any NotificationAuthorizing = DeniedNotifications(),
      launchArguments: [String] = [],
      makeDemoSession: @escaping @MainActor () throws -> ServerSession = ServerSession.demo
    ) -> AppServices {
      AppServices(
        desktop: desktop, defaults: defaults, browserDirectory: browserDirectory,
        flushDrafts: flushDrafts, notificationPermission: notificationPermission,
        launchArguments: launchArguments, makeDemoSession: makeDemoSession)
    }
  }
  final class DeniedNotifications: NotificationAuthorizing {
    var authorization: DesktopNotificationCenter.Authorization { .denied }
    // swiftlint:disable async_without_await
    func refreshAuthorization() async throws(DesktopNotificationError) {}
    func requestAuthorization() async throws(DesktopNotificationError) -> Bool { false }
    // swiftlint:enable async_without_await
  }
  struct LaunchWork {
    let startLocalServer: () -> Void
    let startChaos: () -> Void
    let startUpdater: () -> Void
    func run(isTestHost: Bool, isDemo: Bool) {
      guard !isTestHost else { return }
      if !isDemo { startLocalServer() }
      startChaos()
      startUpdater()
    }
  }
}

// Silences UNUserNotificationCenter in the test host so unit tests do not affect the user's app.
enum TestHostNotifications {
  private typealias Center = UNUserNotificationCenter
  private typealias ErrDone = (@convention(block) (NSError?) -> Void)?
  private typealias AuthDone = (@convention(block) (Bool, NSError?) -> Void)?
  private static let suppressed = OSAllocatedUnfairLock(initialState: 0)
  static var suppressedCount: Int { suppressed.withLock { $0 } }
  static func install() throws(TestHost.IsolationError) {
    let add: @convention(c) (Center, Selector, UNNotificationRequest, ErrDone) -> Void = {
      _, _, _, done in
      Self.suppressed.withLock { $0 += 1 }
      done?(nil)
    }
    let auth: @convention(c) (Center, Selector, UInt, AuthDone) -> Void = { _, _, _, done in
      done?(false, nil)
    }
    let badge: @convention(c) (Center, Selector, Int, ErrDone) -> Void = { _, _, _, done in
      done?(nil)
    }
    let dropObj: @convention(c) (Center, Selector, AnyObject?) -> Void = { _, _, _ in }
    let drop: @convention(c) (Center, Selector) -> Void = { _, _ in }
    try replace("addNotificationRequest:withCompletionHandler:", with: add)
    try replace("requestAuthorizationWithOptions:completionHandler:", with: auth)
    try replace("setBadgeCount:withCompletionHandler:", with: badge)
    for name in [
      "setDelegate:", "setNotificationCategories:", "removeDeliveredNotificationsWithIdentifiers:",
      "removePendingNotificationRequestsWithIdentifiers:",
    ] { try replace(name, with: dropObj) }
    for name in ["removeAllDeliveredNotifications", "removeAllPendingNotificationRequests"] {
      try replace(name, with: drop)
    }
  }
  static func replace<Function>(_ name: String, with function: Function) throws(TestHost
    .IsolationError)
  {
    guard let method = unsafe class_getInstanceMethod(Center.self, NSSelectorFromString(name))
    else { throw .notificationsNotReplaced(method: name) }
    unsafe method_setImplementation(method, unsafeBitCast(function, to: IMP.self))
  }
}
