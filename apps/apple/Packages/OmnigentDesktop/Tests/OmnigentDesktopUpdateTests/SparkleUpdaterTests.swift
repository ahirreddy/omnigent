#if os(macOS)
  import Foundation
  import Sparkle
  import Testing

  @testable import OmnigentDesktopUpdate

  @MainActor
  final class FakeSparkleDriver: SparkleUpdaterDriver {
    enum Write: Equatable {
      case automaticChecks(Bool)
      case automaticDownloads(Bool)
    }

    var storedChecks: Bool
    var storedDownloads: Bool
    var canCheckForUpdates = true
    var allowsAutomaticUpdates = true
    var lastUpdateCheckDate: Date?
    var startError: (any Error)?
    private(set) var writes: [Write] = []
    private(set) var startCount = 0
    private(set) var checkCount = 0

    init(checks: Bool = true, downloads: Bool = false) {
      storedChecks = checks
      storedDownloads = downloads
    }

    var automaticallyChecksForUpdates: Bool {
      get { storedChecks }
      set {
        storedChecks = newValue
        writes.append(.automaticChecks(newValue))
      }
    }

    var automaticallyDownloadsUpdates: Bool {
      get { storedDownloads }
      set {
        storedDownloads = newValue
        writes.append(.automaticDownloads(newValue))
      }
    }

    func start() throws {
      startCount += 1
      if let startError { throw startError }
    }

    func checkForUpdates() { checkCount += 1 }
  }

  @MainActor
  final class IssueLog {
    var issues: [SparkleUpdaterIssue] = []
    var summaries: [String] { issues.map(Self.summary) }

    func updater(_ driver: FakeSparkleDriver) -> SparkleUpdater {
      SparkleUpdater(reportIssue: { self.issues.append($0) }, makeUpdater: { _ in driver })
    }

    static func summary(_ issue: SparkleUpdaterIssue) -> String {
      switch issue {
      case .startFailed(let error): "start failed: \(describe(error))"
      case .updateAborted(let error): "update aborted: \(describe(error))"
      }
    }

    static func describe(_ error: any Error) -> String {
      let nsError = error as NSError
      return "\(nsError.domain) \(nsError.code)"
    }
  }

  @MainActor
  @Suite("Sparkle updater")
  struct SparkleUpdaterTests {
    private func sparkleError(_ code: SUError) -> NSError {
      NSError(domain: SUSparkleErrorDomain, code: Int(code.rawValue))
    }

    @Test("the app's updater targets the main bundle and waits for start")
    func appUpdater() throws {
      let log = IssueLog()
      let updater = SparkleUpdater(reportIssue: { log.issues.append($0) })
      let sparkle = try #require(updater.updater as? SPUUpdater)
      #expect(sparkle.hostBundle == Bundle.main)
      #expect(!sparkle.sessionInProgress)
      #expect(!updater.canCheckForUpdates)
      #expect(log.issues.isEmpty)
    }

    @Test("Sparkle's no-update outcome is dropped while every other abort is reported")
    func aborts() throws {
      let log = IssueLog()
      let updater = SparkleUpdater(reportIssue: { log.issues.append($0) })
      let sparkle = try #require(updater.updater as? SPUUpdater)
      let noUpdate = sparkleError(.noUpdateError)
      let download = sparkleError(.downloadError)
      let sameCodeElsewhere = NSError(domain: NSURLErrorDomain, code: noUpdate.code)
      for error in [noUpdate, download, sameCodeElsewhere] {
        updater.callbacks.updater(sparkle, didAbortWithError: error)
      }
      #expect(
        log.summaries == [
          "update aborted: \(IssueLog.describe(download))",
          "update aborted: \(IssueLog.describe(sameCodeElsewhere))",
        ])
    }

    @Test("start succeeds cleanly or reports and throws startFailed")
    func startLifecycle() throws {
      let okDriver = FakeSparkleDriver()
      let okLog = IssueLog()
      try okLog.updater(okDriver).start()
      #expect(okDriver.startCount == 1 && okLog.issues.isEmpty)

      let failingDriver = FakeSparkleDriver()
      let refusal = sparkleError(.invalidFeedURLError)
      failingDriver.startError = refusal
      let failLog = IssueLog()
      let updater = failLog.updater(failingDriver)
      let thrown = #expect(throws: SparkleUpdaterIssue.self) { try updater.start() }
      let expected = "start failed: \(IssueLog.describe(refusal))"
      #expect(thrown.map(IssueLog.summary) == expected)
      #expect(failLog.summaries == [expected] && failingDriver.startCount == 1)
    }

    @Test("Check for Updates and update preferences forward straight to Sparkle")
    func forwards() {
      let checked = Date(timeIntervalSince1970: 1_800_000_000)
      let driver = FakeSparkleDriver(checks: false, downloads: true)
      driver.canCheckForUpdates = false
      driver.allowsAutomaticUpdates = false
      driver.lastUpdateCheckDate = checked
      let updater = IssueLog().updater(driver)
      #expect(!updater.canCheckForUpdates && !updater.allowsAutomaticUpdates)
      #expect(updater.lastUpdateCheckDate == checked)
      #expect(!updater.automaticallyChecksForUpdates && updater.automaticallyDownloadsUpdates)
      updater.automaticallyChecksForUpdates = true
      updater.automaticallyDownloadsUpdates = false
      #expect(driver.writes == [.automaticChecks(true), .automaticDownloads(false)])
      updater.checkForUpdates()
      #expect(driver.checkCount == 1 && driver.startCount == 0)
    }
  }
#endif
