#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentViewTesting
  import Testing

  @testable import OmnigentBrowser

  @MainActor
  @Suite("Tab model engine coordination", .serialized)
  struct TabModelEngineTests {
    private struct Restored {
      let model: BrowserTabModel
      let tab: FakeTab
      let history: BrowserNavigationHistory
    }

    private func restoredModel() throws -> Restored {
      let (environment, provider) = try makeEnvironment()
      let history = try RestoreStateTests.history()
      let model = environment.restoreTab(
        BrowserTabRestoreState(
          profileID: environment.profiles.defaultProfileID, url: history.current?.url,
          title: "Two", history: history))
      model.activate()
      let tab = try #require(provider.engines[.chromium]?.tabs.first)
      return Restored(model: model, tab: tab, history: history)
    }

    @Test func conversationLinkTracksInFlightAndCommittedURL() throws {
      let (environment, provider) = try makeEnvironment()
      let link = try testURL("https://example.com/first#notes")
      let model = environment.makeTab(url: link)
      #expect(model.urlForConversationLink == link)
      model.activate()
      let tab = try #require(provider.engines[.chromium]?.tabs.first)
      for blank in [nil, try testURL("about:blank")] {
        tab.state.url = blank
        tab.state.isLoading = true
        #expect(model.urlForConversationLink == link)
        tab.state.isLoading = false
        #expect(model.urlForConversationLink == nil)
      }
      let redirected = try testURL("https://example.com/next")
      tab.state.url = redirected
      #expect(model.urlForConversationLink == redirected)
    }

    @Test func restoreTimeoutAndScriptFailuresFallBackToCurrentPage() async throws {
      let timedOut = try restoredModel()
      timedOut.model.restoreTimedOut(ObjectIdentifier(timedOut.model))
      #expect(timedOut.model.isLoading)
      timedOut.model.restoreTimedOut(ObjectIdentifier(timedOut.tab))
      guard case .navigationFailed(_, _, let message)? = timedOut.model.lastError else {
        Issue.record("expected timeout error")
        return
      }
      #expect(message.contains("timed out"))
      #expect(timedOut.tab.loads.last == timedOut.history.current?.url)

      let failed = try restoredModel()
      let failure = BrowserError.scriptFailed(message: "rebuild failed")
      failed.tab.scriptFailure = failure
      failed.tab.state.url = BrowserRestorePlaceholder.startURL
      failed.tab.state.title = "start"
      #expect(try await waitUntil { failed.model.lastError == failure })
      #expect(failed.tab.loads.last == failed.history.current?.url)
    }

    @Test func placeholderGuardsAndSwapFailureFallback() async throws {
      let restored = try restoredModel()
      let (model, tab, history) = (restored.model, restored.tab, restored.history)
      let placeholder = try testURL(
        "about:blank\(BrowserRestorePlaceholder.fragment(for: history.entries[0]))")
      tab.state.isLoading = true
      model.replacePlaceholder(placeholder, in: tab)
      #expect(tab.scripts.isEmpty)
      tab.state.isLoading = false

      tab.state.url = BrowserRestorePlaceholder.startURL
      #expect(try await waitUntil { tab.scripts.contains { $0.contains("history.pushState") } })
      tab.state.url = history.entries[1].url
      #expect(try await waitUntil { !model.isLoading })

      let failure = BrowserError.scriptFailed(message: "no replace")
      tab.scriptFailure = failure
      tab.state.url = placeholder
      #expect(model.title == history.entries[0].title)
      #expect(try await waitUntil { model.lastError == failure })
      #expect(tab.loads.last == history.entries[0].url)
    }

    @Test func pageClosesRespectAppHandler() async throws {
      let (environment, provider) = try makeEnvironment()
      let plain = environment.makeTab(url: try testURL("https://a.example/"))
      plain.activate()
      let plainTab = try #require(provider.engines[.chromium]?.tabs.last)
      plainTab.close()
      #expect(try await waitUntil { plain.isClosed })

      var asked: [UUID] = []
      environment.onCloseTab = { asked.append($0.id) }
      let handled = environment.makeTab(url: try testURL("https://a.example/"))
      handled.activate()
      let handledTab = try #require(provider.engines[.chromium]?.tabs.last)
      handledTab.close()
      #expect(try await waitUntil { asked == [handled.id] })
      #expect(!handled.isClosed)
    }

    @Test func restoreInPlaceDisplayTitlesAndFailingCommands() async throws {
      let (environment, provider) = try makeEnvironment()
      let target = try testURL("https://b.example/")
      let state = BrowserTabRestoreState(
        profileID: environment.profiles.defaultProfileID, url: target, title: "B",
        faviconPNG: try squarePNG(size: 8),
        history: BrowserNavigationHistory(
          entries: [BrowserNavigationEntry(url: target, title: "B")], currentIndex: 0),
        isPinned: true, isMuted: true)

      let sleeping = environment.makeTab(url: try testURL("about:blank"))
      #expect(sleeping.displayTitle == "New Tab")
      sleeping.restore(from: state)
      #expect(sleeping.url == target && sleeping.isPinned && sleeping.favicon != nil)
      #expect(provider.engines[.chromium]?.tabs.isEmpty != false)

      let open = environment.makeTab(url: try testURL("https://a.example/"))
      open.activate()
      open.restore(from: state)
      let tab = try #require(provider.engines[.chromium]?.tabs.last)
      #expect(tab.loads.last == target && tab.state.isMuted)

      let failure = BrowserError.featureUnsupported(feature: "x", engine: .chromium)
      tab.failure = failure
      open.showDevTools()
      #expect(open.lastError == failure)
      open.dismissError()
      open.printPage()
      #expect(try await waitUntil { open.lastError == failure })
      open.dismissError()
      open.viewSource()
      #expect(try await waitUntil { open.lastError == failure })
    }

    @Test func findModelSearchesClearsAndSeedsFromSelection() async throws {
      let (environment, provider) = try makeEnvironment()
      let model = environment.makeTab(url: try testURL("https://a.example/"))
      model.activate()
      let tab = try #require(provider.engines[.chromium]?.tabs.first)
      tab.findResult = BrowserFindResult(matchFound: true, matchCount: 2, activeMatch: 1)
      model.find.query = "cat"
      await model.findNext()
      #expect(model.find.result?.matchCount == 2 && tab.commands.last == "find cat forward false")
      model.find.query = ""
      await model.findNext()
      #expect(model.find.result == nil && tab.commands.last == "stopFinding")

      tab.scriptResult = .string("  needle \n")
      await model.showFindBarSeedingSelection()
      #expect(model.find.isVisible && model.find.query == "needle")
      #expect(BrowserFindModel.seed(fromSelection: "a\nb") == nil)
      #expect(
        BrowserFindModel.seed(
          fromSelection: String(repeating: "x", count: BrowserFindModel.maxSeedLength + 1)) == nil)

      tab.failure = .tabNotReady
      await model.findNext()
      #expect(model.lastError == .tabNotReady && model.find.result == nil)
    }

    @Test func faviconLoadingAndHistoryTitleSync() async throws {
      let (environment, provider) = try makeEnvironment()
      let model = environment.makeTab(url: try testURL("https://a.example/"))
      model.activate()
      let tab = try #require(provider.engines[.chromium]?.tabs.last)
      let file = try temporaryDirectory().appending(path: "tab-icon.png")
      try squarePNG(size: 32).write(to: file)
      tab.state.faviconURL = file
      #expect(try await waitUntil { model.favicon != nil })

      tab.state.faviconURL = FileManager.default.temporaryDirectory.appending(
        path: "gone-\(UUID()).png")
      #expect(try await waitUntil { model.faviconError != nil })
      tab.state.title = "After"
      let history = environment.history(for: model.profileID)
      #expect(try await waitUntil { history.visits.first?.title == "After" })
    }
  }

  @MainActor
  @Suite("Browser environment", .serialized)
  struct BrowserEnvironmentTests {
    private func popup(
      _ provider: FakeProvider, opener: any BrowserTab, profile: BrowserProfile
    ) throws -> BrowserPopup {
      let engine = try provider.engine(for: .chromium)
      let tab = try engine.makeTab(profile: profile, initialURL: nil)
      return BrowserPopup(
        tab: tab, opener: opener, targetURL: try testURL("https://a.example/popup"),
        disposition: .popup, requestedSize: CGSize(width: 300, height: 200))
    }

    @Test func popupRoutingMatchesOpenerOrProfileFallback() throws {
      let (environment, provider) = try makeEnvironment()
      var opened: [(BrowserTabModel, BrowserTabOpenContext)] = []
      environment.onOpenTab = { opened.append(($0, $1)) }
      let model = environment.makeTab(url: try testURL("https://a.example/"))
      model.activate()
      let openerTab = try #require(provider.engines[.chromium]?.tabs.last)
      let fromTab = try popup(provider, opener: openerTab, profile: openerTab.profile)
      environment.presenter.tab(openerTab, didOpen: fromTab)
      #expect(opened.last?.1.opener === model && opened.last?.0.profileID == model.profileID)
      #expect(opened.last?.1.requestedSize == CGSize(width: 300, height: 200))

      let second = try environment.profiles.create(name: "Second", color: .green, avatar: .initials)
      let stranger = FakeTab(kind: .chromium, profile: .ephemeral("stranger"), initialURL: nil)
      environment.presenter.tab(
        stranger, didOpen: try popup(provider, opener: stranger, profile: second.browserProfile))
      #expect(opened.last?.0.profileID == second.id && opened.last?.1.opener == nil)
      environment.presenter.tab(
        stranger, didOpen: try popup(provider, opener: stranger, profile: .ephemeral("unknown")))
      #expect(opened.last?.0.profileID == environment.profiles.defaultProfileID)
    }

    @Test func flushAtQuitPersistsAndToleratesFailure() throws {
      let directory = try temporaryDirectory()
      let (environment, _) = try makeEnvironment(directory: directory)
      let profileID = environment.profiles.defaultProfileID
      let url = try testURL("https://a.example/")
      environment.history(for: profileID).recordVisit(url: url, title: "A")
      NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: nil)
      #expect(try makeEnvironment(directory: directory).0.history(for: profileID).visits.first?.url == url)

      try FileManager.default.removeItem(at: directory)
      try Data("not a folder".utf8).write(to: directory)
      defer { try? FileManager.default.removeItem(at: directory) }
      environment.history(for: profileID).recordVisit(
        url: try testURL("https://b.example/"), title: "B")
      #expect(throws: BrowserError.self) { try environment.flush() }
    }

    @Test func bookmarkAndProfileDeleteFailuresSurfaceErrors() async throws {
      let blocker = try temporaryDirectory().appending(path: "blocker")
      try Data("a file".utf8).write(to: blocker)
      let (blockedEnv, _) = try makeEnvironment(directory: blocker.appending(path: "sub"))
      let model = blockedEnv.makeTab(url: try testURL("https://a.example/"))
      model.toggleBookmark()
      #expect(model.lastError != nil)

      let directory = try temporaryDirectory()
      let (environment, _) = try makeEnvironment(directory: directory)
      let second = try environment.profiles.create(name: "Second", color: .green, avatar: .initials)
      let history = environment.history(for: second.id)
      history.recordVisit(url: try testURL("https://a.example/"), title: "A")
      try history.flush()
      let parents = try FileManager.default.contentsOfDirectory(
        at: directory, includingPropertiesForKeys: nil
      ).filter(\.hasDirectoryPath)
      for parent in parents {
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: parent.path)
      }
      defer {
        for parent in parents {
          try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: parent.path)
        }
      }
      await #expect(throws: BrowserError.self) { try await environment.profiles.delete(id: second.id) }
    }
  }
#endif
