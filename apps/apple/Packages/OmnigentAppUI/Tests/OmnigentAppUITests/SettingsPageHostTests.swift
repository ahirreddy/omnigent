#if os(macOS)
  import AppKit
  import OmnigentAppUI
  import OmnigentUIComponents
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Observation
  import Testing

  /// A window's content, shaped as the app's: a sidebar's list beside a detail, with state only
  /// its views hold (the page it shows and a draft).
  private final class WindowContent: NativeLayoutView, NSTableViewDataSource, NSTableViewDelegate {
    private let context: NativeViewContext
    private let title = NSTextField(labelWithString: "Showing first")
    private let list = NSTableView()

    init(_ context: NativeViewContext) {
      self.context = context
      super.init(frame: .zero)
      list.addTableColumn(NSTableColumn(identifier: .init("session")))
      list.headerView = nil
      list.delegate = self
      list.dataSource = self
      let detail = NativeStack(spacing: 8, insets: ContentInsets(16))
      detail.append(title)
      detail.append(NSButton(title: "Next page", target: self, action: #selector(nextPage)))
      let draft = NSTextField()
      draft.placeholderString = "Draft"
      detail.append(draft)
      for (label, action) in [
        ("Gear", #selector(gear)), ("Appearance", #selector(showAppearance)),
        ("Terminal link", #selector(terminal)), ("Server settings", #selector(server)),
      ] {
        detail.append(NSButton(title: label, target: self, action: action))
      }
      let split = NativeStack(.horizontal, alignment: .fill)
      split.append(list, fixed: 248)
      split.append(detail, share: 1)
      addSubview(split)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { 12 }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
      NSTextField(labelWithString: "Session \(row)")
    }

    @objc private func nextPage() { title.stringValue = "Showing second" }
    @objc private func gear() { context.openSettingsPage?() }
    @objc private func showAppearance() { context.openAppearanceSettings?() }
    @objc private func terminal() { context.openSettingsAt?(.tab(SettingsNavigator.terminalTab)) }
    @objc private func server() {
      context.openSettingsAt?(.server(url: "https://a.test", pane: .importSessions))
    }
  }

  /// The page under Settings.
  @MainActor
  @Observable
  private final class Place {
    var value = "inbox"
  }

  @Suite("A window's Settings page", .serialized, .timeLimit(.minutes(1)))
  @MainActor
  struct SettingsPageHostTests {
    private let navigator = SettingsNavigator()

    private var categories: [SettingsPageCategory] {
      [
        SettingsPageCategory(
          SettingsNavigator.generalTab, systemImage: "gearshape",
          content: NSTextField(labelWithString: "General pane")),
        SettingsPageCategory(
          SettingsNavigator.appearanceTab, systemImage: "paintpalette",
          content: NSTextField(labelWithString: "Appearance pane")),
        SettingsPageCategory(
          SettingsNavigator.terminalTab, systemImage: "apple.terminal",
          content: NSTextField(labelWithString: "Terminal pane")),
        SettingsPageCategory(
          SettingsNavigator.serversTab, systemImage: "network", isWide: true,
          content: NSTextField(labelWithString: "Servers pane")),
      ]
    }

    /// The content's controls, top to bottom.
    enum Control: Int, Sendable {
      case nextPage, draft, gear, appearance, terminal, server
    }

    /// A window with the content under a real Settings page, and where the content's controls are.
    @MainActor
    private struct Window {
      let screen: OffscreenWindow<NSView>
      let controls: [CGRect]

      /// Clicks one of the content's controls where it was laid out.
      func click(_ control: Control) throws {
        let frame = controls[control.rawValue]
        try screen.click(CGPoint(x: frame.midX, y: frame.midY))
      }

      /// Clicks a category's row in the page's sidebar: the list over the content's own.
      func clickCategory(_ row: Int) throws {
        let list = try #require(screen.allViews.compactMap { $0 as? NSTableView }.last)
        let frame = list.convert(list.rect(ofRow: row), to: screen.host)
        try screen.click(CGPoint(x: frame.midX, y: frame.midY))
      }

      func clickBack() throws {
        let back = try #require(
          screen.drawnViews.compactMap { $0 as? NSButton }.first {
            $0.accessibilityIdentifier() == "settings-back"
          })
        try screen.click(back)
      }

      var field: NSTextField? {
        screen.allViews.lazy.compactMap { $0 as? NSTextField }.first { $0.isEditable }
      }
    }

    /// The content under a real Settings page over the test's categories.
    private func window() throws -> Window {
      SystemSideEffects.reset()
      let navigator = navigator
      let categories = categories
      let host = SettingsPageHost(
        navigator: navigator,
        page: { context in
          SettingsPage(
            categories: categories, selection: NativeValue.constant(navigator).tab,
            back: { navigator.close() }
          ).makeView(in: context)
        })
      var context = NativeViewContext(view: host)
      host.configure(&context)
      host.show(WindowContent(context), in: context)
      let screen = OffscreenWindow(host, width: 900, height: 600)
      let controls = screen.controlFrames
      try #require(controls.count == 6, "\(controls)")
      return Window(screen: screen, controls: controls)
    }

    @Test("Settings takes the whole window: the content is neither drawn nor clicked")
    func coversTheContent() async throws {
      let window = try window()
      let screen = window.screen
      defer { screen.close() }
      let field = try #require(window.field)
      #expect(screen.drawnViews.contains(field))
      #expect(try !screen.shows("General pane"))

      navigator.open()
      await screen.settleTasks()
      #expect(try screen.shows("General pane"))
      #expect(!screen.drawnViews.contains(field), "the content is hidden under the page")
      try window.click(.nextPage)

      navigator.close()
      await screen.settleTasks()
      #expect(try screen.shows("Showing first"), "the click under the page reached nothing")
      #expect(screen.drawnViews.contains(field))
      #expect(try !screen.shows("General pane"))
      try window.click(.nextPage)
      #expect(try screen.shows("Showing second"), "the content takes clicks again")
    }

    @Test(
      "Back and Escape return to the content as it was: its page and its draft",
      arguments: ["Back", "Escape"])
    func returnsToTheContent(leaving: String) async throws {
      let window = try window()
      let screen = window.screen
      defer { screen.close() }
      try window.click(.nextPage)
      let field = try #require(window.field)
      try screen.click(field)
      try screen.type("half a thought")
      #expect(try screen.shows("Showing second"))

      try window.click(.gear)
      await window.screen.settleTasks()
      #expect(navigator.isPresented)
      try window.clickCategory(2)
      #expect(navigator.tab == SettingsNavigator.terminalTab)
      #expect(try screen.shows("Terminal pane"))
      if leaving == "Back" {
        try window.clickBack()
      } else {
        #expect(try pressShortcut(screen, keyCode: 53, characters: "\u{1B}", modifiers: []))
      }
      await screen.settleTasks()
      #expect(!navigator.isPresented)
      #expect(try screen.shows("Showing second"))
      #expect(field.stringValue == "half a thought")
      #expect(screen.drawnViews.contains(field))
      #expect(navigator.tab == SettingsNavigator.terminalTab, "Settings reopens where it was")
    }

    @Test(
      "each way in lands on its category",
      arguments: [
        (Control.gear, "General pane"), (.appearance, "Appearance pane"),
        (.terminal, "Terminal pane"), (.server, "Servers pane"),
      ])
    func entryPoints(entry: Control, pane: String) async throws {
      let window = try window()
      let screen = window.screen
      defer { screen.close() }
      try window.click(entry)
      await screen.settleTasks()
      #expect(navigator.isPresented)
      #expect(try screen.shows(pane))
      for other in ["General pane", "Appearance pane", "Terminal pane", "Servers pane"]
      where other != pane {
        #expect(try !screen.shows(other), "\(other) with \(pane)")
      }
    }

    @Test("a link to a server's pane leaves the request for the Servers category")
    func serverPane() throws {
      let window = try window()
      defer { window.screen.close() }
      try window.click(.server)
      #expect(navigator.tab == SettingsNavigator.serversTab)
      let request = try #require(navigator.takeServerRequest())
      #expect(request.url == "https://a.test" && request.pane == .importSessions)
    }

    @Test("the gear opens Settings where it was left, not back on General")
    func reopensWhereItWas() async throws {
      let window = try window()
      defer { window.screen.close() }
      try window.click(.terminal)
      await window.screen.settleTasks()
      try window.clickBack()
      await window.screen.settleTasks()
      #expect(!navigator.isPresented)
      try window.click(.gear)
      await window.screen.settleTasks()
      #expect(try window.screen.shows("Terminal pane"))
    }

    @Test("going somewhere else in the window leaves Settings")
    func leavesOnNavigation() async throws {
      SystemSideEffects.reset()
      let navigator = navigator
      let place = Place()
      let host = SettingsPageHost(
        navigator: navigator,
        page: { _ in NSTextField(labelWithString: "Settings page") })
      host.show(NSTextField(labelWithString: "Content"))
      host.leaveOnNavigation { place.value }
      let screen = OffscreenWindow(host, width: 400, height: 300)
      defer { screen.close() }
      navigator.open(.tab(SettingsNavigator.appearanceTab))
      await screen.settleTasks()
      #expect(try screen.shows("Settings page"))
      place.value = "session"
      await screen.settleTasks()
      #expect(!navigator.isPresented)
      #expect(try !screen.shows("Settings page"))
    }
  }

  @Suite("Settings navigation: the Mac's page")
  @MainActor
  struct SettingsPagePresentationTests {
    @Test("opening shows the page at a destination, or where it was; closing goes back")
    func openAndClose() {
      let navigator = SettingsNavigator()
      #expect(!navigator.isPresented)
      navigator.open()
      #expect(navigator.isPresented && navigator.tab == SettingsNavigator.generalTab)
      navigator.open(.tab(SettingsNavigator.appearanceTab))
      #expect(navigator.isPresented && navigator.tab == SettingsNavigator.appearanceTab)
      navigator.close()
      #expect(!navigator.isPresented && navigator.tab == SettingsNavigator.appearanceTab)
      navigator.close()
      #expect(!navigator.isPresented)
    }

    @Test("the window's action shows the page at a tab or a server's pane")
    func action() {
      let navigator = SettingsNavigator()
      let open = OpenSettingsDestinationAction.settingsPage(navigator)
      open(.tab(SettingsNavigator.appearanceTab))
      #expect(navigator.isPresented && navigator.tab == SettingsNavigator.appearanceTab)
      navigator.close()
      open(.server(url: "https://a.test", pane: nil))
      #expect(navigator.isPresented && navigator.tab == SettingsNavigator.serversTab)
      #expect(navigator.takeServerRequest()?.url == "https://a.test")
      #expect(navigator.takeServerRequest() == nil)
    }
  }
#endif
