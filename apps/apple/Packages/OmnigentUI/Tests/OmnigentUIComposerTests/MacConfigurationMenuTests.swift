#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor
  @Suite("Mac composer configuration", .serialized)
  struct MacConfigurationMenuTests {
    @Test("A compact session menu uses its offered width up to the model cap")
    func compactWidth() throws {
      let menu = ConfigurationMenu(
        configuration: ComposerSamples.codexConfiguration, actions: ComposerActionLog().actions,
        isCompact: true)
      func target(width: CGFloat) throws -> CGSize {
        let context = NativeViewContext().setting(\.composerLayoutStyle, .card)
        let strip = NativeStack(alignment: .start, views: [menu.makeView(in: context)])
        let window = OffscreenWindow(strip, width: width, height: 100)
        defer { window.close() }
        let button = try #require(
          window.allViews.compactMap { $0 as? MacConfigurationButton }.first)
        #expect(button.accessibilityIdentifier() == "composer-configuration")
        return button.bounds.size
      }
      let narrow = try target(width: 85)
      let medium = try target(width: 120)
      let roomy = try target(width: 320)
      #expect(narrow.width == 85 && medium.width == 120)
      #expect(roomy.width > medium.width && roomy.width < 320)
      #expect(narrow.height == roomy.height)
      let label = NSTextField(labelWithString: ComposerSamples.codexConfiguration.modelTitle)
      label.font = .preferredFont(forTextStyle: .callout)
      let effort = NSTextField(
        labelWithString: ComposerSamples.codexConfiguration.effortTitle ?? "")
      effort.font = label.font
      let naturalWidth =
        label.intrinsicContentSize.width + Theme.Spacing.small
        + effort.intrinsicContentSize.width + Theme.Spacing.extraSmall * 2
      let full = ConfigurationMenu(
        configuration: ComposerSamples.codexConfiguration, actions: ComposerActionLog().actions)
      let controls = NativeStack(
        alignment: .start,
        views: [
          full.makeView(in: NativeViewContext().setting(\.composerLayoutStyle, .card))
        ])
      let regular = OffscreenWindow(controls, width: 400, height: 100)
      defer { regular.close() }
      let button = try #require(regular.allViews.compactMap { $0 as? MacConfigurationButton }.first)
      #expect(button.bounds.width == ceil(naturalWidth))
      try regular.withAccessibilityTree {
        let frame = try regular.accessibilityFrame("composer-configuration")
        #expect(frame.contains(button.convert(button.bounds, to: regular.host)))
      }
    }

    @Test(
      "Activity updates keep Chat and CLI controls and route their actions to the current owner",
      arguments: [false, true])
    func activityUpdates(cli: Bool) async throws {
      let old = ComposerActionLog()
      let current = ComposerActionLog()
      let draft = NativeValue.local("editing")
      let context = NativeViewContext()
      var state = ComposerSamples.idle
      func source(_ log: ComposerActionLog) -> ComposerView {
        var composer = ComposerView(draft: draft, state: state, actions: log.actions)
        composer.isCLI = cli
        return composer
      }
      let root = source(old).makeView(in: context)
      let screen = OffscreenWindow(root)
      defer { screen.close() }
      let model = try #require(screen.allViews.compactMap { $0 as? MacConfigurationButton }.first)
      let saved = try #require(model.items?.actions.selectModel)
      let requests = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "composer-pull-requests"
        })
      let editor = try #require(screen.textView)
      draft.value = "still editing"
      await screen.settleTasks()
      state.tray?.contextFraction = 0.85
      state.tray?.pullRequestStatus = .running
      source(current).update(root, in: context)
      await screen.settleTasks()
      #expect(screen.allViews.contains { $0 === model })
      #expect(screen.allViews.contains { $0 === requests })
      #expect(screen.textView === editor && editor.string == "still editing")
      saved("full")
      requests.performClick(nil)
      #expect(old.events.isEmpty)
      #expect(current.events == ["model:full", "pullRequests"])
    }

    @Test("The session's configuration menu follows the live catalog and keeps the draft")
    func liveSessionCatalog() async throws {
      let log = ComposerActionLog()
      let model = ComposerScreenModel(draft: "still editing", state: ComposerSamples.idle)
      let screen = openComposer(model, log.actions)
      defer { screen.close() }
      let button = try #require(
        screen.allViews.compactMap { $0 as? MacConfigurationButton }.first {
          !$0.isHiddenOrHasHiddenAncestor
        })
      #expect(button.accessibilityRole() == .popUpButton)
      let editor = try #require(screen.textView)
      model.state.configuration?.isApplying = true
      await screen.settleTasks()
      #expect(!button.isEnabled)
      #expect(!button.accessibilityPerformShowMenu())
      #expect(button.subviews.contains { $0 is NSProgressIndicator })

      model.state.configuration?.isApplying = false
      model.state.configuration?.errorMessage = "Catalog refresh is pending"
      model.state.configuration?.modelOptions = [
        ModelOption(id: "light", displayName: "Light"),
        ModelOption(id: "full", displayName: "Full"),
      ]
      model.state.configuration?.selectedModelId = "light"
      await screen.settleTasks()
      #expect(button.isEnabled)
      #expect(button.accessibilityLabel()?.contains("Light") == true)
      let target = try screen.withAccessibilityTree {
        try screen.accessibilityFrame("composer-configuration")
      }
      let menu = try screen.openMenu(CGPoint(x: target.midX, y: target.midY))
      #expect(menuTitles(menu).contains("Catalog refresh is pending"))
      try screen.choose("Full", in: menu)
      #expect(log.events == ["model:full"])
      try screen.withAccessibilityTree {
        let control = try #require(
          try screen.accessibilityElement("composer-configuration") as? any NSAccessibilityProtocol)
        #expect(control.accessibilityRole() == .popUpButton)
        let previous = SystemSideEffects.record.poppedUpMenuCount
        #expect(control.accessibilityPerformPress())
        #expect(SystemSideEffects.record.poppedUpMenuCount == previous + 1)
      }
      #expect(screen.textView === editor)
      #expect(editor.string == "still editing")
    }
  }
#endif
