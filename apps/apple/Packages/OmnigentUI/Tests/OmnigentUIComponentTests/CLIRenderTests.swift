#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("CLI style rendering", .serialized)
  struct CLIRenderTests {
    private struct ThemeCase {
      let name: String
      let theme: OmnigentTheme
      let scheme: InterfaceScheme
    }

    private static let themes = [
      ThemeCase(name: "nord", theme: .nord, scheme: .dark),
      ThemeCase(name: "omnigent-dark", theme: .omni, scheme: .dark),
      ThemeCase(name: "omnigent-light", theme: .omni, scheme: .light),
      ThemeCase(name: "github-light", theme: .github, scheme: .light),
    ]

    private func renderScreen(
      _ scenario: CLIPreviewScenario, style: TranscriptStyle = .cli,
      rendering: OutputRendering = .styled, theme: OmnigentTheme = .nord,
      width: CGFloat, height: CGFloat, scheme: InterfaceScheme, layout: LayoutWidth,
      touch: Bool = false
    ) throws -> RenderSupport.Rendered {
      try RenderSupport.render(width: width, height: height, scheme: scheme, layout: layout) {
        var context = $0
        context.omnigentTheme = theme
        context.transcriptAppearance = TranscriptAppearance(
          style: style, outputRendering: rendering)
        if touch { context.composerLayoutStyle = .touch }
        return CLIPreviewScreen(scenario: scenario).makeView(in: context)
      }
    }

    @Test("both styles render every scenario in every output rendering")
    func smoke() throws {
      for scenario in CLIPreviewScenario.allCases {
        for style in TranscriptStyle.allCases {
          for rendering in OutputRendering.allCases {
            let rendered = try renderScreen(
              scenario, style: style, rendering: rendering, width: 900, height: 900,
              scheme: .dark, layout: .regular)
            #expect(
              RenderSupport.inkCoverage(rendered) > 0.01,
              "\(scenario) \(style) \(rendering) rendered blank")
          }
        }
      }
    }

    /// The fraction of sampled pixels that differ between two renders of the same size.
    private func difference(_ first: RenderSupport.Rendered, _ second: RenderSupport.Rendered)
      -> Double
    {
      guard first.size == second.size else { return 1 }
      // Renders stored alike compare their bytes, which differ exactly where the colors do.
      let (firstImage, secondImage) = (first.image, second.image)
      let storedAlike =
        firstImage.bitsPerPixel == secondImage.bitsPerPixel
        && firstImage.bytesPerRow == secondImage.bytesPerRow
        && firstImage.colorSpace == secondImage.colorSpace
      let stored = storedAlike ? AccentBudgetTests.StoredPixels(firstImage) : nil
      let otherStored = stored == nil ? nil : AccentBudgetTests.StoredPixels(secondImage)
      var differing = 0
      var samples = 0
      for row in stride(from: 0, to: firstImage.pixelsHigh, by: 2) {
        for column in stride(from: 0, to: firstImage.pixelsWide, by: 2) {
          samples += 1
          let differs =
            if let stored, let otherStored {
              stored.key(column, row) != otherStored.key(column, row)
            } else {
              firstImage.colorAt(x: column, y: row) != secondImage.colorAt(x: column, y: row)
            }
          if differs { differing += 1 }
        }
      }
      return samples == 0 ? 0 : Double(differing) / Double(samples)
    }

    private func transcript(
      _ style: TranscriptStyle, actions: ConversationActions, focus: TranscriptFocus? = nil
    ) throws -> RenderSupport.Rendered {
      try RenderSupport.render(width: 900, height: 900, scheme: .dark, layout: .regular) {
        var context = $0
        context.omnigentTheme = .nord
        context.transcriptAppearance = TranscriptAppearance(style: style)
        context.transcriptFocus = focus
        if style == .cli { context.applyCLIPalette() }
        return TranscriptView(state: CLIPreviewData.conversation(.markdown), actions: actions)
          .makeView(in: context)
      }
    }

    @Test("static CLI rendering has no action controls until hover or focus")
    func staticRenderingHasNoControls() throws {
      let none = ConversationActions()
      let all = ConversationActions(
        forkFrom: { _ in }, messageURL: { _ in URL(string: "https://example.com/m") })
      func render(_ style: TranscriptStyle, _ actions: ConversationActions) throws
        -> RenderSupport.Rendered
      {
        try transcript(style, actions: actions)
      }
      // CLI looks the same whether Copy, Fork and Copy link exist or not: nothing is drawn.
      #expect(difference(try render(.cli, none), try render(.cli, all)) == 0)
      // Chat keeps the last answer's row shown, so the same comparison sees Fork and Copy link.
      #expect(difference(try render(.chat, none), try render(.chat, all)) > 0)
    }

    @Test("a message link flashes its CLI row")
    @MainActor
    func linkedMessageFlashes() throws {
      let state = CLIPreviewData.conversation(.markdown)
      let target = try #require(state.rows.first { $0.role == .user }?.id)
      let focus = TranscriptFocus()
      func render() throws -> RenderSupport.Rendered {
        try transcript(.cli, actions: ConversationActions(), focus: focus)
      }
      let plain = try render()
      focus.flash(target)
      let flashed = try render()
      try RenderSupport.write(flashed, name: "cli-message-flash")
      #expect(difference(plain, flashed) > 0.005, "the linked CLI row did not flash")
    }

    @Test("the touch composer and the Appearance screen render at phone width")
    func touch() throws {
      for scenario in [CLIPreviewScenario.markdown, .streaming] {
        let phone = try renderScreen(
          scenario, width: 393, height: 852, scheme: .dark, layout: .compact, touch: true)
        #expect(RenderSupport.inkCoverage(phone) > 0.01)
        try RenderSupport.write(phone, name: "cli-touch-\(scenario.rawValue)")
      }
      let defaults = try #require(UserDefaults(suiteName: "cli-render-appearance"))
      let settings = try RenderSupport.render(
        width: 393, height: 1_100, scheme: .light, layout: .compact
      ) {
        AppearanceSettingsView(preferences: ThemePreferences(defaults: defaults))
          .makeView(in: $0.setting(\.omnigentTheme, .omni))
      }
      #expect(RenderSupport.inkCoverage(settings) > 0.01)
      try RenderSupport.write(settings, name: "cli-appearance-settings")
    }

    @Test("the reference screenshots' scenarios in Nord and the other themes")
    func screenshots() throws {
      for themeCase in Self.themes {
        let (name, theme, scheme) = (themeCase.name, themeCase.theme, themeCase.scheme)
        let markdown = try renderScreen(
          .markdown, theme: theme, width: 990, height: 860, scheme: scheme,
          layout: .regular)
        try RenderSupport.write(markdown, name: "cli-\(name)")
        let agents = try renderScreen(
          .agents, theme: theme, width: 990, height: 920, scheme: scheme, layout: .regular)
        try RenderSupport.write(agents, name: "cli-\(name)-agents")
      }
      for rendering in OutputRendering.allCases {
        let rendered = try renderScreen(
          .markdown, rendering: rendering, width: 990, height: 860, scheme: .dark,
          layout: .regular)
        try RenderSupport.write(rendered, name: "cli-render-\(rendering.rawValue)-nord")
      }
      for scenario in [CLIPreviewScenario.approval, .streaming] {
        let rendered = try renderScreen(
          scenario, width: 990, height: 760, scheme: .dark, layout: .regular)
        try RenderSupport.write(rendered, name: "cli-nord-\(scenario.rawValue)")
      }
      let phone = try renderScreen(
        .agents, theme: .nord, width: 393, height: 852, scheme: .dark, layout: .compact)
      try RenderSupport.write(phone, name: "cli-iphone")
      let chatPlain = try renderScreen(
        .markdown, style: .chat, rendering: .plain, theme: .omni, width: 990,
        height: 860, scheme: .dark, layout: .regular)
      try RenderSupport.write(chatPlain, name: "cli-chat-plain")
    }
  }
#endif
