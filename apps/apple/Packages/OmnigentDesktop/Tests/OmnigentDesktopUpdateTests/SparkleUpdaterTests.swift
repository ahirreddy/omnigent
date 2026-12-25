#if os(macOS)
  import Foundation
  import Sparkle
  import Testing

  @testable import OmnigentDesktopUpdate

  @MainActor private final class FakeSparkleDriver: SparkleUpdaterDriver {
    var automaticallyChecksForUpdates = false
    var automaticallyDownloadsUpdates = true
    var canCheckForUpdates = false
    var allowsAutomaticUpdates = false
    var lastUpdateCheckDate: Date? = Date(timeIntervalSince1970: 1_800_000_000)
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
    @Test func updaterLifecycleAndForwarding() throws {
      func desc(_ issue: SparkleUpdaterIssue) -> String {
        switch issue {
        case .startFailed(let err): "s:\((err as NSError).domain):\((err as NSError).code)"
        case .updateAborted(let err): "a:\((err as NSError).domain):\((err as NSError).code)"
        }
      }
      var issues: [SparkleUpdaterIssue] = []
      let app = SparkleUpdater(reportIssue: { issues.append($0) })
      let spu = try #require(app.updater as? SPUUpdater)
      let dom = SUSparkleErrorDomain
      let noUpd = NSError(domain: dom, code: Int(SUError.noUpdateError.rawValue))
      let dlErr = NSError(domain: dom, code: Int(SUError.downloadError.rawValue))
      let ref = NSError(domain: dom, code: Int(SUError.invalidFeedURLError.rawValue))
      let urlErr = NSError(domain: NSURLErrorDomain, code: noUpd.code)
      for err in [noUpd, dlErr, urlErr] { app.callbacks.updater(spu, didAbortWithError: err) }
      let drv = FakeSparkleDriver()
      let upd = SparkleUpdater(reportIssue: { issues.append($0) }, makeUpdater: { _ in drv })
      try upd.start()
      drv.startError = ref
      let thrown = #expect(throws: SparkleUpdaterIssue.self) { try upd.start() }
      let expStart = "s:\(dom):\(ref.code)"
      let fwdRead =
        !upd.canCheckForUpdates && !upd.allowsAutomaticUpdates
        && upd.lastUpdateCheckDate == drv.lastUpdateCheckDate
        && !upd.automaticallyChecksForUpdates && upd.automaticallyDownloadsUpdates
      (upd.automaticallyChecksForUpdates, upd.automaticallyDownloadsUpdates) = (true, false)
      upd.checkForUpdates()
      let expIssues = ["a:\(dom):\(dlErr.code)", "a:\(urlErr.domain):\(urlErr.code)", expStart]
      #expect(spu.hostBundle == Bundle.main && !spu.sessionInProgress && !app.canCheckForUpdates)
      #expect(issues.map(desc) == expIssues && drv.startCount == 2 && thrown.map(desc) == expStart)
      #expect(fwdRead && drv.checkCount == 1 && drv.automaticallyChecksForUpdates)
      #expect(!drv.automaticallyDownloadsUpdates)
    }
  }
#endif
