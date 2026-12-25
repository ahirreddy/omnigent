import Foundation
import ObjectiveC
import OmnigentAppUI
import OmnigentDesktop

enum TestHost {
  static func isHosting(environment: [String: String], hasXCTest: Bool) -> Bool {
    ["XCTestConfigurationFilePath", "XCTestBundlePath", "XCTestSessionIdentifier"].contains {
      environment[$0] != nil
    } && hasXCTest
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
    let defaults: UserDefaults
    let root: URL
    var browserDirectory: URL { root.appending(path: "Browser", directoryHint: .isDirectory) }
    init(
      suite: String, root: URL, bundleIdentifier: String? = Bundle.main.bundleIdentifier
    ) throws(IsolationError) {
      guard suite != bundleIdentifier, let defaults = UserDefaults(suiteName: suite) else {
        throw .defaultsUnavailable(suite: suite)
      }
      defaults.removePersistentDomain(forName: suite)
      do {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      } catch { throw .directoryUnavailable(path: root.path, reason: error.localizedDescription) }
      (self.defaults, self.root) = (defaults, root)
      defaults.set(root.appending(path: "Tabs").path, forKey: AppServices.tabsDirectoryKey)
    }
    static func forHostProcess() throws(IsolationError) -> Self {
      try Self(
        suite: "ai.omnigent.test-host",
        root: FileManager.default.temporaryDirectory.appending(
          path: "omnigent-test-host-\(ProcessInfo.processInfo.processIdentifier)",
          directoryHint: .isDirectory))
    }
    func replaceStandardDefaults(
      selector: Selector = #selector(getter: UserDefaults.standard)
    ) throws(IsolationError) {
      guard let method = unsafe class_getClassMethod(UserDefaults.self, selector) else {
        throw .standardDefaultsNotReplaced
      }
      nonisolated(unsafe) let defaults = defaults
      let standard: @convention(block) (AnyObject) -> UserDefaults = { _ in unsafe defaults }
      unsafe method_setImplementation(method, imp_implementationWithBlock(standard))
    }
    func makeDesktop(
      managedDomains: [String] = [],
      localServerCapability: LocalServerCapability = .unavailable(
        .disabled("This process hosts unit tests."))
    ) -> DesktopController {
      var dependencies = LocalServerManager.Dependencies.live(
        records: LocalServerRecordStore(
          directory: root.appending(path: "LocalServer", directoryHint: .isDirectory)))
      (dependencies.environment, dependencies.homeDirectory) = ([:], root)
      let desktop = DesktopController(
        defaults: defaults, managedDomains: managedDomains,
        localServerCapability: localServerCapability, localServerDependencies: dependencies)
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
    static func takeNotificationTaps(isTestHost: Bool, install: () -> Void) {
      if !isTestHost { install() }
    }
  }
}
