#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import OmnigentViewTesting
  import Testing

  @testable import OmnigentBrowser

  extension DataViewTests {
    @Test("Unavailable extensions wrap their reason, expose their actions, and permit removal")
    func unavailableExtensionRow() throws {
      let item = BrowserExtension(
        record: .init(id: "example", folderPath: "/example", source: .unpacked, enabled: true),
        manifest: nil, problem: "The manifest cannot be read from the selected folder.")
      var removed: String?
      let preferences = MacInstalledExtensions(
        items: [item], showDetails: { _ in Issue.record("Unavailable details opened") },
        remove: { removed = $0.id },
        setEnabled: { _, _ in Issue.record("Unavailable state changed") })
      var context = NativeViewContext()
      context.isRightToLeft = true
      let controls = MacInstalledExtensions.Controls()
      controls.apply(preferences, in: context)
      let screen = OffscreenWindow(controls, width: 320, height: 500)
      defer { screen.close() }
      let group = try #require(
        screen.allViews.first { $0.accessibilityIdentifier() == "settings.extensions.example" })
      let children = try #require(group.accessibilityChildren())
      let label = try #require(children.compactMap { $0 as? NSTextField }.first)
      let more = try #require(children.compactMap { $0 as? NSPopUpButton }.first)
      let toggle = try #require(children.compactMap { $0 as? NSSwitch }.first)
      #expect(
        label.stringValue.contains("Unavailable") && label.stringValue.contains(item.problem ?? ""))
      #expect(!toggle.isEnabled && toggle.frame.maxX <= more.frame.minX)
      #expect(more.frame.maxX <= label.frame.minX)
      let textSize = try #require(label.cell).cellSize(
        forBounds:
          NSRect(x: 0, y: 0, width: label.bounds.width, height: .greatestFiniteMagnitude))
      #expect(label.bounds.height >= textSize.height)
      let frame = more.convert(more.bounds, to: screen.host)
      let menu = try screen.openMenu(CGPoint(x: frame.midX, y: frame.midY))
      #expect(menu.item(withTitle: "Details…")?.isEnabled == false)
      try screen.choose("Remove…", in: menu)
      #expect(removed == item.id)
    }

    @Test("Extension commands keep the installed row and its settings when the store changes")
    func extensionCommands() async throws {
      let directory = try temporaryDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let store = BrowserExtensionStore(directory: directory)
      let first = try store.inspect(
        folder: writeExtension(genericManifest(), in: directory.appending(path: "first")),
        source: .unpacked)
      let (environment, provider) = try makeEnvironment(directory: directory, extensions: store)
      let screen = OffscreenWindow(
        BrowserSettingsHost(BrowserSettingsSections.extensions(environment: environment)),
        width: 540, height: 520)
      defer { screen.close() }
      #expect(!screen.allViews.contains { $0 is MacInstalledExtensions.Controls })
      try store.install(first)
      await screen.catchUp()
      let prefix = "settings.extensions." + first.id
      let row = try #require(screen.allViews.first { $0.accessibilityIdentifier() == prefix })
      #expect(row.accessibilityChildren()?.count == 3)
      func control<T: NSControl>(_ id: String, _: T.Type) throws -> T {
        try #require(
          screen.allViews.compactMap { $0 as? T }.first { $0.accessibilityIdentifier() == id })
      }
      let enabled = try control(prefix + ".enabled", NSSwitch.self)
      #expect(enabled.state == .on)
      enabled.performClick(nil)
      await screen.catchUp()
      #expect(store.extension(id: first.id)?.record.enabled == false)
      let more = try control(prefix + ".more", NSPopUpButton.self)
      #expect(screen.window.makeFirstResponder(more))
      let second = try store.inspect(
        folder: writeExtension(
          genericManifest(name: "Second", key: nil), in: directory.appending(path: "second")),
        source: .unpacked)
      try store.install(second)
      await screen.catchUp()
      #expect(try control(prefix + ".more", NSPopUpButton.self) === more)
      #expect(screen.window.firstResponder === more)
      let bounds = more.convert(more.bounds, to: screen.host)
      let point = CGPoint(x: bounds.midX, y: bounds.midY)
      let menu = try screen.openMenu(point)
      #expect(menu.items.map(\.title).contains("Details…"))
      #expect(menu.items.map(\.title).contains("Remove…"))
      try screen.choose("Details…", in: menu)
      await screen.catchUp()
      #expect(screen.window.attachedSheet != nil)
      #expect(store.extensions.count == 2 && provider.requests.isEmpty)
    }
  }
#endif
