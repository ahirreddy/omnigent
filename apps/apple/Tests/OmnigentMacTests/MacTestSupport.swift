import Darwin
import Foundation
import OSLog
import OmnigentAppUI
import OmnigentCoreFFI
import OmnigentDesktop
import OmnigentStores
import OmnigentTestSupport
import Testing

#if OMNIGENT_CHROMIUM
  @testable import OmnigentMac
#else
  @testable import OmnigentMacAppStore
#endif

/// One test's own preferences, files and services, so nothing reaches the user's. Tests in the
/// host share a bundle identifier with the user's copy of the app, so they must not build
/// `AppServices` or `DesktopController` over the defaults.
@MainActor
final class TestScratch {
  let isolation: TestHost.Isolation
  let suite: String
  let desktop: DesktopController
  let services: AppServices

  init(
    managedByOwnSuite: Bool = false, launchArguments: [String] = [],
    notificationPermission: (any NotificationAuthorizing)? = nil,
    flushDrafts: @escaping () -> Void = {},
    localServerCapability: LocalServerCapability = .unavailable(.disabled("A hosted unit test.")),
    makeDemoSession: (@MainActor () throws -> ServerSession)? = nil
  ) throws {
    suite = "ai.omnigent.tests.\(UUID().uuidString)"
    isolation = try TestHost.Isolation(
      suite: suite,
      root: FileManager.default.temporaryDirectory.appending(
        path: suite, directoryHint: .isDirectory))
    desktop = isolation.makeDesktop(
      managedDomains: managedByOwnSuite ? [suite] : [],
      localServerCapability: localServerCapability)
    let permission = notificationPermission ?? TestHost.DeniedNotifications()
    if let makeDemoSession {
      services = isolation.makeServices(
        desktop: desktop, flushDrafts: flushDrafts, notificationPermission: permission,
        launchArguments: launchArguments, makeDemoSession: makeDemoSession)
    } else {
      services = isolation.makeServices(
        desktop: desktop, flushDrafts: flushDrafts, notificationPermission: permission,
        launchArguments: launchArguments)
    }
  }

  var defaults: UserDefaults { isolation.defaults }

  /// Removes the preferences and files; call in a `defer`.
  func remove() {
    defaults.removePersistentDomain(forName: suite)
    do {
      try FileManager.default.removeItem(at: isolation.root)
    } catch CocoaError.fileNoSuchFile {
      // Nothing was written.
    } catch {
      Issue.record("Could not remove \(isolation.root.path): \(error)")
    }
  }
}

/// What the app logged in this process, so a test can see a failure was reported.
enum AppLog {
  static func messages(containing text: String) throws -> [String] {
    let store = try OSLogStore(scope: .currentProcessIdentifier)
    let subsystem = Bundle.main.bundleIdentifier ?? "ai.omnigent.mac"
    return try store.getEntries().compactMap { $0 as? OSLogEntryLog }
      .filter { $0.subsystem == subsystem && $0.composedMessage.contains(text) }
      .map(\.composedMessage)
  }

  static func waitFor(_ text: String, count: Int = 1) async throws -> Bool {
    for _ in 0..<100 {
      if try messages(containing: text).count >= count { return true }
      try await Task.sleep(for: .milliseconds(50))
    }
    return false
  }
}

/// A server session over a core with fake transports: nothing reaches the network or the Keychain.
@MainActor
enum FakeServerSession {
  static func make(http: FakeHttpTransport) throws -> ServerSession {
    let core = try ClientCore(
      http: http, streams: FakeEventStreamTransport(), sockets: FakeWebSocketTransport(),
      clock: TestClock(), scheduler: TestScheduler(), secureStore: InMemorySecureStore(),
      entropy: FixedEntropySource(),
      config: HostConfig(urlPolicy: .development, oidcRedirect: .none))
    return ServerSession(connection: ConnectionStore(core: core))
  }
}

/// Whether the tests run in a virtual machine, where they may put windows on screen.
enum VirtualMachine {
  static var isPresent: Bool {
    var present: Int32 = 0
    var size = MemoryLayout<Int32>.size
    return unsafe sysctlbyname("kern.hv_vmm_present", &present, &size, nil, 0) == 0
      && present == 1
  }
}

/// Suites that use `SystemSideEffects`, which replaces window ordering and sheets for the whole
/// process, stay out of the VM run: its real sheet and window suites need the real ones.
enum HostedOffscreen {
  static var isAllowed: Bool { !VirtualMachine.isPresent }
}
