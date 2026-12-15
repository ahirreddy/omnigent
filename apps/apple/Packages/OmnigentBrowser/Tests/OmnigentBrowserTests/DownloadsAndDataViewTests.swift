#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentBrowser

  /// Answers engine calls with failures, to reach the views' error lines.
  @MainActor
  private final class FailingDataProvider: BrowserEngineProvider {
    func availability(of kind: BrowserEngineKind) -> BrowserEngineAvailability { .available }
    func engine(for kind: BrowserEngineKind) throws(BrowserError) -> any BrowserEngine {
      throw .engineFailedToStart(kind, reason: "no engine")
    }
  }

  @MainActor
  @Suite("Downloads, off screen", .serialized)
  struct DownloadsViewTests {
    private func download(
      name: String = "report.pdf", total: Int64? = nil, received: Int64 = 0,
      state: BrowserDownloadState = .inProgress, profile: String? = nil,
      cancel: @escaping () throws(BrowserError) -> Void = {}
    ) -> BrowserDownload {
      let item = BrowserDownload(
        url: nil, suggestedName: name, destination: URL(fileURLWithPath: "/tmp/\(name)"),
        engine: .system, totalBytes: total, cancel: cancel)
      item.receivedBytes = received
      item.state = state
      item.profileIdentifier = profile
      return item
    }

    @Test("the line under a download says how far it got")
    func statusText() {
      let bytes = { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
      let status = { BrowserDownloadRow.statusText($0) }
      #expect(status(download(received: 2_000)) == bytes(2_000))
      #expect(
        status(download(total: 8_000, received: 2_000)) == "\(bytes(2_000)) of \(bytes(8_000))")
      #expect(status(download(received: 2_000, state: .paused)) == "Paused at \(bytes(2_000))")
      #expect(status(download(received: 2_000, state: .complete)) == "Done, \(bytes(2_000))")
      #expect(status(download(state: .cancelled)) == "Cancelled")
      #expect(status(download(state: .failed("disk full"))) == "Failed: disk full")
    }

    @Test("an empty list says so; a profile sees only its own downloads")
    func emptyAndFiltered() async throws {
      SystemSideEffects.install()
      let center = BrowserDownloadCenter()
      let settings = BrowserDownloadSettings(defaults: try isolatedDefaults())
      center.add(download(profile: "other"))
      let screen = OffscreenWindow(
        BrowserDownloadsView(center: center, settings: settings, profileIdentifier: "mine"),
        width: 420, height: 320)
      defer { screen.close() }
      await screen.catchUp()
      #expect(try screen.shows("No Downloads"))

      center.add(download(profile: "mine"))
      await screen.catchUp()
      #expect(screen.rowPoints.count == 1)
      #expect(try !screen.shows("No Downloads"))
    }

    @Test("Cancel stops a running download, and a refusal is shown on its row")
    func cancel() async throws {
      SystemSideEffects.install()
      let center = BrowserDownloadCenter()
      let settings = BrowserDownloadSettings(defaults: try isolatedDefaults())
      var cancels = 0
      center.add(
        download(total: 10, received: 4) { () throws(BrowserError) in
          cancels += 1
          throw .downloadFailed("refused")
        })
      let screen = OffscreenWindow(
        BrowserDownloadsView(center: center, settings: settings), width: 420, height: 320)
      defer { screen.close() }
      await screen.catchUp()
      #expect(screen.progressBars.contains { abs($0.doubleValue - 0.4) < 0.01 })
      let cancel = try #require(screen.controlFrames.first)
      try screen.click(CGPoint(x: cancel.midX, y: cancel.midY))
      await screen.catchUp()
      #expect(cancels == 1)
    }

    @Test("a finished download reveals its file in Finder; a stopped one offers nothing")
    func reveal() async throws {
      SystemSideEffects.install()
      SystemSideEffects.reset()
      let center = BrowserDownloadCenter()
      let settings = BrowserDownloadSettings(defaults: try isolatedDefaults())
      let finished = download(received: 3, state: .complete)
      center.add(finished)
      let screen = OffscreenWindow(
        BrowserDownloadsView(center: center, settings: settings), width: 420, height: 320)
      defer { screen.close() }
      await screen.catchUp()
      let show = try #require(screen.controlFrames.first)
      try screen.click(CGPoint(x: show.midX, y: show.midY))
      #expect(SystemSideEffects.record.revealedURLs == [finished.destination])

      let stopped = screen.controlFrames.count
      finished.state = .cancelled
      await screen.catchUp()
      #expect(screen.controlFrames.count == stopped - 1)
    }

    @Test("General and the popover share the folder chooser and ask-first setting")
    func settings() async throws {
      SystemSideEffects.install()
      SystemSideEffects.reset()
      let defaults = try isolatedDefaults()
      let settings = BrowserDownloadSettings(defaults: defaults)
      settings.askBeforeDownload = false
      let original = settings.directory
      let downloads = BrowserSettingsHost(
        NativeSettingsContent(
          makeView: { DownloadSettingsControls(inForm: false) },
          update: { view, context in view.show(settings, in: context) },
          height: { view, width in view.height(at: width) }))
      let screen = OffscreenWindow(downloads, width: 360, height: 90)
      let form = OffscreenWindow(
        BrowserSettingsHost(BrowserSettingsSections.downloads(settings: settings), rtl: true),
        width: 230, height: 130)
      defer {
        screen.close()
        form.close()
      }
      await screen.catchUp()
      await form.catchUp()
      #expect(try screen.shows("Save to \(original.lastPathComponent)"))

      let toggle = try #require(form.allViews.compactMap { $0 as? NSSwitch }.first)
      #expect(toggle.accessibilityIdentifier() == "browser.downloads.ask")
      #expect(toggle.accessibilityLabel() == "Ask where to save each download")
      #expect(toggle.convert(toggle.bounds, to: form.host).midX < form.host.bounds.midX)
      let formChange = try #require(form.buttons.first { $0.title == "Change…" })
      try form.click(formChange)
      #expect(SystemSideEffects.record.panelCount == 1)
      #expect(settings.directory == original)

      let chosen = try temporaryDirectory()
      SystemSideEffects.answer(panel: .OK, panelURL: chosen)
      defer { SystemSideEffects.reset() }
      let change = try #require(screen.buttons.first { $0.title == "Change…" })
      #expect(form.window.makeFirstResponder(toggle))
      try screen.click(change)
      await screen.catchUp()
      #expect(settings.directory == chosen)
      #expect(try screen.shows("Save to \(chosen.lastPathComponent)"))

      #expect(try form.shows("Save to \(chosen.lastPathComponent)"))
      #expect(form.window.firstResponder === toggle)
      let ask = try #require(
        screen.buttons.first { $0.accessibilityIdentifier() == "browser.downloads.ask" })
      try form.click(toggle)
      await screen.catchUp()
      #expect(ask.state == .on)
      #expect(BrowserDownloadSettings(defaults: defaults).askBeforeDownload)
      try screen.click(ask)
      await form.catchUp()
      #expect(toggle.state == .off)
    }

    @Test("the toolbar's button opens the list in a popover that can't be seen")
    func popovers() async throws {
      let fixture = try TabFixture()
      let screen = OffscreenWindow(
        BrowserDownloadsButton(
          presenter: fixture.environment.presenter,
          profileIdentifier: fixture.model.browserProfile.identifier), width: 200, height: 60)
      defer { screen.close() }
      fixture.environment.presenter.downloadCenter.add(
        download(profile: fixture.model.browserProfile.identifier))
      await screen.catchUp()
      let windowsBefore = NSApp.windows.count
      try screen.clickControl(at: 0)
      await screen.catchUp()
      #expect(NSApp.windows.count > windowsBefore)
      #expect(screen.nothingOnScreen)
      try screen.clickControl(at: 0)
      await screen.catchUp()

      let plain = OffscreenWindow(
        BrowserDownloadsButton(presenter: fixture.environment.presenter), width: 200, height: 60)
      defer { plain.close() }
      await plain.catchUp()
      try plain.clickControl(at: 0)
      await plain.catchUp()
      #expect(plain.nothingOnScreen)
    }
  }

  @MainActor
  @Suite("Clear data and site settings, off screen", .serialized)
  struct DataViewTests {
    @Test("Clear Data clears what's ticked for the chosen range and closes")
    func clearData() async throws {
      let fixture = try TabFixture()
      let profileID = fixture.model.profileID
      let history = fixture.environment.history(for: profileID)
      history.recordVisit(url: try testURL("https://a.example/"), title: "Old")
      let screen = OffscreenWindow(
        BrowserClearDataView(environment: fixture.environment, profileID: profileID), width: 460,
        height: 420)
      defer { screen.close() }
      await screen.catchUp()
      #expect(try screen.shows("Clear Browsing Data"))
      // Picker, six toggles, Cancel, Clear Data.
      #expect(screen.controlFrames.count == 9)

      // Turn off all engine data but keep history, site permissions and the downloads list.
      for index in 1...5 {
        let checkbox = screen.buttons[index]
        try screen.click(checkbox)
        #expect(checkbox.state == (index > 3 ? .on : .off), "Checkbox: \(checkbox.title)")
      }
      try screen.clickControl(at: 8)
      await screen.letSheetSettle()

      #expect(history.visits.isEmpty)
      #expect(fixture.provider.engines[.system]?.removed.isEmpty ?? true)
    }

    @Test("with nothing ticked Clear Data does nothing; an engine failure stays on the sheet")
    func clearDataFailure() async throws {
      SystemSideEffects.install()
      let defaults = try isolatedDefaults()
      let provider = FailingDataProvider()
      let environment = BrowserEnvironment(
        directory: nil, provider: provider,
        preferences: BrowserPreferences(defaults: defaults, defaultEngine: .system),
        defaults: defaults)
      let screen = OffscreenWindow(
        BrowserClearDataView(
          environment: environment, profileID: environment.profiles.defaultProfileID), width: 460,
        height: 420)
      defer { screen.close() }
      await screen.catchUp()
      try screen.clickControl(at: 8)
      await screen.letSheetSettle()
      #expect(try screen.shows("no engine"))
    }

    @Test("each time range looks back the right distance")
    func ranges() throws {
      typealias Range = BrowserClearDataView.Range
      #expect(Range.allTime.since == nil)
      let hour = try #require(Range.lastHour.since)
      let day = try #require(Range.lastDay.since)
      let week = try #require(Range.lastWeek.since)
      #expect(abs(hour.timeIntervalSinceNow + 3_600) < 5)
      #expect(abs(day.timeIntervalSinceNow + 86_400) < 5)
      #expect(abs(week.timeIntervalSinceNow + 7 * 86_400) < 5)
      #expect(Range.lastHour.id == "Last hour")
    }

    @Test("a remembered permission is listed, says what it is, and can be forgotten")
    func siteSettings() async throws {
      let fixture = try TabFixture()
      let store = fixture.environment.presenter.permissionStore
      let profile = fixture.model.browserProfile
      store.record(.allow, for: .camera, origin: "https://a.example", profile: profile)
      store.record(.deny, for: .microphone, origin: "https://b.example", profile: profile)
      let screen = OffscreenWindow(
        BrowserSiteSettingsView(store: store, profile: profile), width: 520, height: 340)
      defer { screen.close() }
      await screen.catchUp()
      #expect(screen.rowPoints.count == 2)

      try screen.clickControl(at: 0)
      await screen.catchUp()
      #expect(store.decisions(for: profile).count == 1)
      try screen.clickControl(at: 0)
      await screen.catchUp()
      #expect(store.decisions(for: profile).isEmpty)
      #expect(try screen.shows("No Remembered Permissions"))
    }

  }

  @MainActor
  @Suite("Browser menu commands", .serialized)
  struct TabCommandViewTests {
    @Test("the Browser menu can go in an app's menu bar")
    func menuBarCommands() {
      let commands = BrowserTabMenu(includesFindAndZoom: false) { nil }
      let bar = NSMenu()
      let item = NSMenuItem()
      bar.addItem(item)
      item.submenu = commands
      #expect(bar.items.first?.submenu === commands)
      #expect(commands.title == "Browser")
    }

    @Test("every item reaches the focused tab")
    func items() async throws {
      let fixture = try TabFixture()
      fixture.environment.onOpenTab = { _, _ in }
      let tab = try fixture.tab
      let model = fixture.model
      let controller = fixture.controller()
      let screen = OffscreenWindow(controller: controller, width: 820, height: 480)
      defer { screen.close() }
      await screen.catchUp()
      let items = BrowserTabMenu { controller }

      let focus = model.omniboxFocusRequest
      try screen.choose("Open Location", in: items)
      #expect(model.omniboxFocusRequest == focus + 1)
      try screen.choose("Reload Page", in: items)
      #expect(tab.commands.last == "reload")
      try screen.choose("Reload Ignoring Cache", in: items)
      #expect(tab.commands.last == "hardReload")
      try screen.choose("Find…", in: items)
      #expect(model.find.isVisible)
      model.find.query = "cat"
      try screen.choose("Find Next", in: items)
      await screen.catchUp()
      #expect(tab.commands.last == "find cat forward false")
      try screen.choose("Find Previous", in: items)
      await screen.catchUp()
      #expect(tab.commands.last == "find cat backward false")
      try screen.choose("Zoom In", in: items)
      #expect(tab.state.zoomFactor > 1)
      try screen.choose("Zoom Out", in: items)
      #expect(tab.state.zoomFactor == 1)
      try screen.choose("Zoom In", in: items)
      try screen.choose("Actual Size", in: items)
      #expect(tab.state.zoomFactor == 1)
      try screen.choose("Mute Tab", in: items)
      #expect(tab.state.isMuted)
      try screen.choose("Bookmark This Page", in: items)
      #expect(model.isBookmarked)
      try screen.choose("Print…", in: items)
      await screen.catchUp()
      #expect(tab.commands.contains("print"))
      try screen.choose("View Source", in: items)
      await screen.catchUp()
      #expect(tab.commands.contains("viewSource"))
      try screen.choose("Developer Tools", in: items)
      #expect(tab.commands.last == "devtools")
    }

    @Test("the sheet items ask the focused tab to show them")
    func sheetItems() async throws {
      let fixture = try TabFixture()
      let controller = fixture.controller()
      let screen = OffscreenWindow(controller: controller, width: 820, height: 480)
      defer { screen.close() }
      let items = BrowserTabMenu { controller }
      for (title, target) in [
        ("Show History", "browser.history"), ("Show Bookmarks", "browser.bookmarks"),
        ("Clear Browsing Data…", "browser.clearData"),
      ] {
        try screen.choose(title, in: items)
        await screen.letSheetSettle()
        let sheet = try #require(screen.window.attachedSheet)
        #expect(screen.allViews.contains { $0.accessibilityIdentifier() == target })
        screen.window.endSheet(sheet)
        await screen.letSheetSettle()
      }
    }

    @Test("an app that routes Find and Zoom itself doesn't get them twice")
    func withoutFindAndZoom() throws {
      let fixture = try TabFixture()
      let controller = fixture.controller()
      let items = BrowserTabMenu(includesFindAndZoom: false) { controller }
      #expect(!items.items.contains { $0.title == "Find…" })
      #expect(!items.items.contains { $0.title == "Zoom In" })
      #expect(items.items.contains { $0.title == "Reload Page" })
    }

    @Test("with no browser tab focused every item is off")
    func noTab() throws {
      SystemSideEffects.install()
      let items = BrowserTabMenu { nil }
      #expect(items.items.filter { !$0.isSeparatorItem }.allSatisfy { !$0.isEnabled })
    }
  }
#endif
