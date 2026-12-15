#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing
  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension RemoteHostHistoryTests {
    @Test("A configured host is visible immediately and a search includes the collapsed archive")
    func findConfiguredHosts() async throws {
      let aliases = RemoteHostInventory.AliasDiscovery(
        configured: { Set((0..<12).map { "extra-\($0)" } + ["compute_missing.ssh"]) },
        sshFiles: { ["compute_old.ssh": Date.distantPast] })
      let live = RemoteHostInventory(
        tools: [], aliases: aliases, discover: { [:] },
        status: { _ in
          Issue.record("Unexpected status probe")
          return .init(state: "")
        })
      let provider = RemoteHostProvider(
        name: "Compute", instanceTypes: [], live: live, run: { _, _, _, _ in NSView() })
      let list = RemoteHostList(provider: provider, defaultType: "small", records: []) { _, _ in }
      let screen = hostInventory(list)
      defer { screen.close() }
      #expect(try await screen.waitUntil { try screen.shows("compute_missing.ssh") })
      #expect(try screen.shows("Archived hosts (1)"))
      #expect(try !screen.shows("compute_old.ssh"))
      try screen.type("OLD", intoField: 0)
      #expect(try await screen.waitUntil { try screen.shows("compute_old.ssh") })
      try screen.withAccessibilityTree {
        _ = try screen.accessibilityElement("remote-host-alias-compute_old.ssh")
        #expect(throws: OffscreenWindowError.self) {
          try screen.accessibilityElement("remote-host-alias-compute_missing.ssh")
        }
      }
      #expect(screen.menus.isEmpty)
    }

    @Test("An offscreen remembered host can be reached by scrolling and by native search")
    func largeInventory() async throws {
      let names = (1000..<1080).map { "worker-\($0)" }
      let known = Dictionary(uniqueKeysWithValues: names.map { ($0, "\($0).example.test") })
      let live = RemoteHostInventory(
        tools: [], portHistory: { _ in [] }, resources: { _ in [] }, discover: { known },
        status: { name in
          .init(state: "running", hostname: known[name], region: "east", type: "small")
        })
      let provider = RemoteHostProvider(
        name: "Compute", instanceTypes: ["small"], knownInstances: known, live: live,
        run: { _, _, _, _ in NSView() })
      var started: [String] = []
      let list = RemoteHostList(
        provider: provider, defaultType: "small", records: []
      ) { operation, name in
        if operation == .start("small") { started.append(name) }
      }
      let screen = hostInventory(list)
      defer { screen.close() }
      let first = try #require(names.first)
      let last = try #require(names.last)
      let search = try #require(screen.fields.first as? NSSearchField)
      let scroll = try #require(search.enclosingScrollView)
      let document = try #require(scroll.documentView)
      #expect(screen.hostActions.count < names.count / 2)
      #expect(screen.visibleHostAction(first, in: scroll) != nil)
      try #require(await screen.waitUntil { try screen.shows(containing: "Checked ") })
      let bottom = scroll.contentView.constrainBoundsRect(
        CGRect(origin: CGPoint(x: 0, y: document.bounds.maxY), size: scroll.contentView.bounds.size)
      )
      scroll.contentView.scroll(to: bottom.origin)
      scroll.reflectScrolledClipView(scroll.contentView)
      screen.settle()
      try #require(await screen.waitUntil { screen.visibleHostAction(last, in: scroll) != nil })
      try screen.startHost(last, in: scroll)
      scroll.contentView.scroll(to: .zero)
      scroll.reflectScrolledClipView(scroll.contentView)
      screen.settle()
      #expect(screen.visibleHostAction(first, in: scroll) != nil)
      try screen.type(last, intoField: 0)
      #expect(search.currentEditor() != nil)
      try #require(await screen.waitUntil { screen.visibleHostAction(last, in: scroll) != nil })
      try screen.startHost(last, in: scroll)
      search.selectText(nil)
      try screen.press(keyCode: 51, characters: "\u{7f}")
      #expect(search.stringValue.isEmpty)
      try #require(await screen.waitUntil { screen.visibleHostAction(first, in: scroll) != nil })
      try screen.startHost(first, in: scroll)
      #expect(started == [last, last, first])
    }
  }

  @MainActor
  extension OffscreenWindow {
    fileprivate var hostActions: [MacDeferredMenuButton] {
      allViews.compactMap { $0 as? MacDeferredMenuButton }
    }

    fileprivate func visibleHostAction(_ name: String, in scroll: NSScrollView)
      -> MacDeferredMenuButton?
    {
      let clip = scroll.contentView
      return hostActions.first {
        $0.cell?.accessibilityLabel() == "Actions for \(name)" && !$0.isHiddenOrHasHiddenAncestor
          && !$0.visibleRect.isEmpty && clip.bounds.intersects($0.convert($0.bounds, to: clip))
      }
    }

    fileprivate func startHost(_ name: String, in scroll: NSScrollView) throws {
      let button = try #require(visibleHostAction(name, in: scroll))
      try choose("Start and connect", in: openMenu(button))
    }
  }
#endif
