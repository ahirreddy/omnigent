#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import SwiftUI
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
        let window = OffscreenWindow(
          menu.environment(\.composerLayoutStyle, .card).frame(width: width, alignment: .leading),
          width: 400, height: 100)
        defer { window.close() }
        return try window.withAccessibilityTree {
          try window.accessibilityFrame("composer-configuration").size
        }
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
      let regular = OffscreenWindow(
        ConfigurationMenu(
          configuration: ComposerSamples.codexConfiguration, actions: ComposerActionLog().actions
        )
        .environment(\.composerLayoutStyle, .card), width: 400, height: 100)
      defer { regular.close() }
      try regular.withAccessibilityTree {
        let size = try regular.accessibilityFrame("composer-configuration").size
        #expect(size.width == naturalWidth)
      }
    }

    @Test("The session's configuration menu follows the live catalog and keeps the draft")
    func liveSessionCatalog() throws {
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
      screen.settle()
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
      screen.settle()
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
