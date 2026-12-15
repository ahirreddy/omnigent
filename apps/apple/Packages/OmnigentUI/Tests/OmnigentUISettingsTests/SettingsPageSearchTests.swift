#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Settings page, searched", .serialized)
  @MainActor
  struct SettingsPageSearchTests {
    private let selection = EditedValue("General")
    private let focusRequest = EditedValue(false)
    private let log = ActionLog()
    private let family = EditedValue("")
    private let familyReady = EditedValue(true)

    private final class FontRow: NativeLayoutView {
      private let field: ContentField
      private let ready: EditedValue<Bool>
      private let observation = NativeObservation()
      private var context: NativeViewContext
      private lazy var request = AppKitSettingsRow(
        "settings.code-font-family", row: field, control: field.field)

      init(ready: EditedValue<Bool>, family: EditedValue<String>, in context: NativeViewContext) {
        self.context = context
        self.ready = ready
        field = ContentField("Font family", text: family.binding, in: context)
        super.init(frame: .zero)
        addSubview(field)
        observation.bind {
          ready.value
        } update: { [weak self] loaded in
          guard let self else { return }
          field.isHidden = !loaded
          update(self.context)
        }
      }

      func update(_ context: NativeViewContext) {
        self.context = context
        if ready.value { _ = request.update(in: context) }
      }

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        request.revealIfMounted()
      }

      override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
        field.preferredSize(in: limit)
      }
    }

    private var categories: [SettingsPageCategory] {
      [
        SettingsPageCategory(
          "General", systemImage: "gearshape",
          content: NSTextField(labelWithString: "General pane")),
        SettingsPageCategory(
          "Appearance", systemImage: "paintpalette",
          make: { context in
            let toggle = SettingsSwitchRow(
              title: "Mode", detail: "", identifier: "settings.appearance",
              isOn: .constant(true))
            return NativeStack(
              spacing: 12,
              views: [
                toggle.makeView(in: context),
                FontRow(ready: familyReady, family: family, in: context),
              ])
          },
          update: { pane, context in
            (pane.subviews.last as? FontRow)?.update(context)
          }),
        SettingsPageCategory(
          "Servers", systemImage: "network", isWide: true,
          content: NSTextField(labelWithString: "Servers pane")),
      ]
    }

    private func screen() -> OffscreenWindow<NSView> {
      SystemSideEffects.reset()
      let log = log
      let entries = SettingsSearchIndex.entries(
        SettingsSearchScope(
          categories: categories.map(\.id), serverPanes: [.archived], serversCategory: "Servers",
          isMac: true))
      let search = SettingsSearchConfiguration(
        entries: entries, focusRequest: focusRequest.binding,
        openServerPane: { log.record("pane \($0.rawValue)") })
      return OffscreenWindow(
        SettingsPage(
          categories: categories, selection: selection.binding, search: search,
          back: { log.record("back") }
        )
        .makeView(), width: 900, height: 600)
    }

    private func type(_ text: String, in screen: OffscreenWindow<NSView>) throws {
      let field = try #require(screen.searchFields.first)
      screen.window.makeFirstResponder(field)
      try screen.type(text)
      screen.settle(0.1)
    }

    @Test("typing lists matches in place of the categories, and Return opens the first")
    func returnOpensFirst() throws {
      let screen = screen()
      defer { screen.close() }
      try type("dark", in: screen)
      #expect(try screen.shows("Appearance › Theme"))
      #expect(try !screen.shows("Servers"))
      try screen.press(keyCode: 36, characters: "\r")
      screen.settle(0.3)
      #expect(selection.value == "Appearance")
      #expect(try screen.shows("Mode"))
      #expect(try screen.shows("Servers"), "the categories are back")
    }

    @Test("Return puts subsequent typing in the matched field, including a repeated result")
    func resultFocusesItsOwnField() async throws {
      let screen = screen()
      defer { screen.close() }
      for text in ["Menlo", "Mono"] {
        try type("code font family", in: screen)
        try screen.press(keyCode: 36, characters: "\r")
        await screen.settleTasks()
        screen.settle()
        try screen.type(text)
        #expect(family.value.hasSuffix(text))
        #expect(try #require(screen.searchFields.first).stringValue.isEmpty)
      }
    }

    @Test("A result waits for a control loaded after the destination pane opens")
    func delayedResult() async throws {
      familyReady.value = false
      let screen = screen()
      defer { screen.close() }
      try type("code font family", in: screen)
      try screen.press(keyCode: 36, characters: "\r")
      await screen.settleTasks()
      #expect(selection.value == "Appearance")
      familyReady.value = true
      await screen.settleTasks()
      screen.settle()
      try screen.type("Mono")
      #expect(family.value == "Mono")
    }

  }

  extension SettingsPageSearchTests {
    @Test("A delayed result leaves focus in a newer search")
    func newQueryCancelsPendingFocus() async throws {
      familyReady.value = false
      let screen = screen()
      defer { screen.close() }
      try type("code font family", in: screen)
      try screen.press(keyCode: 36, characters: "\r")
      await screen.settleTasks()
      try type("keyboard", in: screen)
      familyReady.value = true
      await screen.settleTasks()
      try screen.type(" x")
      #expect(try #require(screen.searchFields.first).stringValue == "keyboard x")
      #expect(family.value.isEmpty)
    }

    @Test("Search keeps its table, field and highlighted result as available results change")
    func searchRetainsNavigation() throws {
      let general = SettingsSearchEntry(
        id: "general", title: "Setting one", location: "General", target: .category("General"))
      let theme = SettingsSearchEntry(
        id: "theme", title: "Setting two", location: "Appearance", target: .category("Appearance"))
      func page(_ entries: [SettingsSearchEntry]) -> SettingsPage {
        SettingsPage(
          categories: categories, selection: selection.binding,
          search: .init(
            entries: entries, focusRequest: focusRequest.binding, openServerPane: { _ in }),
          back: {})
      }
      let view = page([general, theme]).makeView()
      let screen = OffscreenWindow(view, width: 900, height: 600)
      defer { screen.close() }
      let table = try #require(screen.list)
      let field = try #require(screen.searchFields.first)
      try type("setting", in: screen)
      #expect(screen.list === table && field.currentEditor() != nil)
      #expect(screen.window.makeFirstResponder(table))
      try screen.selectRow(0)
      try screen.press(keyCode: 125, characters: "\u{F701}")
      #expect(table.selectedRow == 1 && selection.value == "General")
      page([theme, general]).update(view, in: .init())
      screen.settle()
      #expect(screen.list === table && table.selectedRow == 0)
      #expect(screen.window.firstResponder === table)
      try screen.press(keyCode: 36, characters: "\r")
      screen.settle()
      #expect(selection.value == "Appearance")
      #expect(screen.searchFields.first === field && field.stringValue.isEmpty)
      #expect(screen.list === table && table.selectedRow == 1)
    }

    @Test("An empty search result keeps the field and the mounted pane")
    func searchingOnlyUpdatesSidebar() throws {
      let log = ActionLog()
      let general = SettingsPageCategory("General", systemImage: "gearshape") {
        log.record("build")
        return NSTextField(labelWithString: "General pane")
      }
      let screen = OffscreenWindow(
        SettingsPage(
          categories: [general], selection: selection.binding,
          search: .init(entries: [], focusRequest: focusRequest.binding, openServerPane: { _ in }),
          back: { log.record("back") }
        ).makeView(), width: 900, height: 600)
      defer { screen.close() }
      let field = try #require(screen.searchFields.first)
      let mounted = log.entries
      #expect(!mounted.isEmpty)
      try type("missing", in: screen)
      #expect(try screen.shows("No Results for “missing”"))
      #expect(screen.searchFields.first === field && field.currentEditor() != nil)
      #expect(log.entries == mounted)
      try screen.press(keyCode: 53, characters: "\u{1B}")
      screen.settle()
      #expect(try !screen.shows("No Results for “missing”"))
      #expect(screen.list?.numberOfRows == 1)
      #expect(log.entries == mounted)
    }

    @Test("VoiceOver can read a shortcut's keys and open its sheet from the results")
    func accessibleShortcut() throws {
      let entry = SettingsSearchEntry(
        id: "find", title: "Find", location: "Keyboard Shortcuts", keys: "⌘F", target: .shortcut)
      let screen = OffscreenWindow(
        SettingsPage(
          categories: categories, selection: selection.binding,
          search: .init(
            entries: [entry], focusRequest: focusRequest.binding, openServerPane: { _ in }),
          back: {}
        ).makeView(), width: 900, height: 600)
      defer { screen.close() }
      try type("find", in: screen)
      try screen.withAccessibilityTree {
        let row = try #require(
          try screen.accessibilityElement("settings-search-result-find")
            as? MacSettingsNavigationCell)
        #expect(row.accessibilityRole() == .button)
        #expect(row.accessibilityLabel() == "Find, Keyboard Shortcuts, ⌘F")
        #expect(row.accessibilityPerformPress())
      }
      screen.settle()
      #expect(screen.window.attachedSheet != nil)
      #expect(selection.value == "General")
    }

    @Test("a server pane result asks for that pane")
    func serverPane() throws {
      let screen = screen()
      defer { screen.close() }
      try type("archived sessions", in: screen)
      try screen.press(keyCode: 36, characters: "\r")
      #expect(log.entries == ["pane archived"])
    }

    @Test("Escape clears a query before it leaves Settings")
    func escapeClearsFirst() throws {
      let screen = screen()
      defer { screen.close() }
      try type("theme", in: screen)
      try screen.press(keyCode: 53, characters: "\u{1B}")
      screen.settle(0.1)
      #expect(log.entries.isEmpty)
      #expect(try #require(screen.searchFields.first).stringValue.isEmpty)
      #expect(try screen.pressShortcut(keyCode: 53, characters: "\u{1B}", modifiers: []))
      #expect(log.entries == ["back"])
    }

    @Test("Search Settings… puts the keyboard in the field")
    func focusRequestFocuses() async throws {
      focusRequest.value = true
      let screen = screen()
      defer { screen.close() }
      await screen.settleTasks()
      screen.settle(0.1)
      let field = try #require(screen.searchFields.first)
      // AppKit declares the field editor's `delegate` unowned(unsafe); it is only compared.
      let delegate = unsafe (screen.window.firstResponder as? NSText)?.delegate
      #expect(delegate === field)
      #expect(!focusRequest.value)
    }
  }
#endif
