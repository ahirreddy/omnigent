#if os(macOS)
  import Foundation
  import Sparkle
  import Testing

  @testable import OmnigentDesktopUpdate

  @MainActor
  private final class FakeSparkleDriver: SparkleUpdaterDriver {
    var automaticallyChecksForUpdates = true
    var automaticallyDownloadsUpdates = false
    var canCheckForUpdates = true
    var allowsAutomaticUpdates = true
    var lastUpdateCheckDate: Date?
    var startError: (any Error)?
    var startCount = 0
    var checkCount = 0
    func start() throws {
      startCount += 1
      if let startError { throw startError }
    }
    func checkForUpdates() { checkCount += 1 }
  }

  @MainActor @Suite struct SparkleUpdaterTests {
    private func desc(_ issue: SparkleUpdaterIssue) -> String {
      switch issue {
      case .startFailed(let err): "s:\((err as NSError).domain):\((err as NSError).code)"
      case .updateAborted(let err): "a:\((err as NSError).domain):\((err as NSError).code)"
      }
    }

    @Test func updaterLifecycleAndForwarding() throws {
      var issues: [SparkleUpdaterIssue] = []
      let app = SparkleUpdater(reportIssue: { issues.append($0) })
      let spu = try #require(app.updater as? SPUUpdater)
      let noUpd = NSError(domain: SUSparkleErrorDomain, code: Int(SUError.noUpdateError.rawValue))
      let dlErr = NSError(domain: SUSparkleErrorDomain, code: Int(SUError.downloadError.rawValue))
      let urlErr = NSError(domain: NSURLErrorDomain, code: noUpd.code)
      for err in [noUpd, dlErr, urlErr] { app.callbacks.updater(spu, didAbortWithError: err) }
      #expect(spu.hostBundle == Bundle.main && !spu.sessionInProgress && !app.canCheckForUpdates)
      #expect(
        issues.map(desc) == [
          "a:\(dlErr.domain):\(dlErr.code)", "a:\(urlErr.domain):\(urlErr.code)",
        ])
      let drv = FakeSparkleDriver()
      var startIssues: [SparkleUpdaterIssue] = []
      let upd = SparkleUpdater(reportIssue: { startIssues.append($0) }, makeUpdater: { _ in drv })
      try upd.start()
      let ref = NSError(
        domain: SUSparkleErrorDomain, code: Int(SUError.invalidFeedURLError.rawValue))
      drv.startError = ref
      let thrown = #expect(throws: SparkleUpdaterIssue.self) { try upd.start() }
      let expStart = "s:\(ref.domain):\(ref.code)"
      let checked = Date(timeIntervalSince1970: 1_800_000_000)
      (drv.automaticallyChecksForUpdates, drv.automaticallyDownloadsUpdates) = (false, true)
      (drv.canCheckForUpdates, drv.allowsAutomaticUpdates, drv.lastUpdateCheckDate) = (
        false, false, checked
      )
      let fwdRead =
        !upd.canCheckForUpdates && !upd.allowsAutomaticUpdates && upd.lastUpdateCheckDate == checked
        && !upd.automaticallyChecksForUpdates && upd.automaticallyDownloadsUpdates
      (upd.automaticallyChecksForUpdates, upd.automaticallyDownloadsUpdates) = (true, false)
      upd.checkForUpdates()
      #expect(drv.startCount == 2 && thrown.map(desc) == expStart)
      #expect(startIssues.map(desc) == [expStart] && fwdRead && drv.checkCount == 1)
      #expect(drv.automaticallyChecksForUpdates && !drv.automaticallyDownloadsUpdates)
    }
  }
#endif
