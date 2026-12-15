#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// Both composers render what the shared state carries: command output, `@` mentions, task
  /// indicators, context use and the connection row. Set `OMNIGENT_UI_RENDER_DIR` to keep PNGs.
  @Suite("Chat and CLI composers show the same state", .serialized)
  @MainActor
  struct ComposerStyleParityRenderTests {
    private static var busyState: ComposerViewState {
      var state = ComposerSamples.idle
      state.commandNotice = "Items in context: 12\nTokens: 48,200 of 200,000"
      state.mentions = ["Sources/App.swift", "Tests/"]
      state.connection = ComposerConnectionNotice(message: "Reconnecting\u{2026}")
      var tray = state.tray ?? ComposerTray()
      tray.pullRequest = "#42"
      tray.contextFraction = 0.42
      tray.indicators = ComposerTaskIndicators(
        backgroundTasks: 2, goal: ComposerGoal(objective: "Ship the fix", status: "active"))
      state.tray = tray
      return state
    }

    private func render(
      _ style: TranscriptStyle, state: ComposerViewState, width: CGFloat = 760,
      layout: LayoutWidth = .regular
    ) throws -> RenderSupport.Rendered {
      var extras = ComposerExtraActions(reconnect: {}, dismissCommandNotice: {})
      extras.removeMention = { _ in }
      let view = TranscriptComposer(
        draft: ComposerDraft(get: { "" }, set: { _ in }), state: state,
        actions: ComposerActions(send: {}, extras: extras), focusRequest: 0,
        hasTextChanged: { _ in }
      )
      return try RenderSupport.render(width: width, scheme: .dark, layout: layout) { values in
        var context = values
        context.transcriptAppearance = TranscriptAppearance(style: style, outputRendering: .styled)
        context.applyCLIPalette()
        return view.makeView(in: context)
      }
    }

    private func renderError(_ style: TranscriptStyle, canRetry: Bool) throws
      -> RenderSupport.Rendered
    {
      let row = Row(
        id: "err", role: .tool,
        activity: Activity(
          kind: .error, title: "Response error", summary: "Rate limit exceeded",
          isFailure: true, recovery: .continue))
      var actions = ConversationActions()
      if canRetry { actions.retryFailedTurn = { _ in } }
      return try RenderSupport.render(width: 760, scheme: .dark, layout: .regular) { values in
        var context = values
        context.conversationActions = actions
        context.transcriptAppearance = TranscriptAppearance(style: style, outputRendering: .styled)
        context.applyCLIPalette()
        if style == .cli { return CLIActivityLine(row: row).makeView(in: context) }
        return ActivityRowView(row: row).makeView(in: context)
      }
    }

    /// The ink drawn, not its share: Retry may add a row and so a taller image.
    private static func ink(_ rendered: RenderSupport.Rendered) -> Double {
      RenderSupport.inkCoverage(rendered) * rendered.size.width * rendered.size.height
    }

    /// Pixels in the code role's green, which only the folder draws on the status line.
    private static func greenInk(_ rendered: RenderSupport.Rendered) -> Int {
      let image = rendered.image
      var count = 0
      for row in 0..<image.pixelsHigh {
        for column in 0..<image.pixelsWide {
          guard let color = image.colorAt(x: column, y: row) else { continue }
          let green = color.greenComponent
          if green > 0.4, green > color.redComponent + 0.15, green > color.blueComponent + 0.15 {
            count += 1
          }
        }
      }
      return count
    }

    private func renderStatusLine(directory: String?, width: CGFloat) throws
      -> RenderSupport.Rendered
    {
      var state = Self.busyState
      state.commandNotice = nil
      state.mentions = []
      state.connection = nil
      state.isRunning = true
      state.context?.directory = directory
      state.tray?.directory = directory
      let view = CLIStatusLine(
        state: state, actions: ComposerActions(send: {}), warnings: [],
        showsWarnings: .constant(false)
      )
      return try RenderSupport.render(width: width, scheme: .dark, layout: .regular) { values in
        var context = values
        context.transcriptAppearance = TranscriptAppearance(style: .cli, outputRendering: .styled)
        context.applyCLIPalette()
        return view.makeView(in: context)
      }
    }

    @Test("the CLI status line keeps the folder's name when every indicator shows")
    func statusLineKeepsTheFolder() throws {
      func folderInk(width: CGFloat) throws -> Int {
        let with = try renderStatusLine(directory: "/Users/ahir/src/omnigent", width: width)
        try RenderSupport.write(with, name: "cli-status-line-\(Int(width))")
        let without = try renderStatusLine(directory: nil, width: width)
        return Self.greenInk(with) - Self.greenInk(without)
      }
      let roomy = try folderInk(width: 1400)
      let narrow = try folderInk(width: 760)
      // "…/omnigent" is about 10 of the path's 24 characters; a lone separator draws no green.
      #expect(narrow > roomy / 4, "the folder was squeezed away (\(narrow) of \(roomy))")
      #expect(CLIDirectoryText.minimumText("/Users/ahir/src/omnigent") == "\u{2026}/omnigent")
      #expect(CLIDirectoryText.minimumText("omnigent") == "omnigent")
    }

    @Test("a recoverable error offers Retry in both styles")
    func errorRowsOfferRetry() throws {
      for style in TranscriptStyle.allCases {
        let withRetry = try renderError(style, canRetry: true)
        try RenderSupport.write(withRetry, name: "error-retry-\(style)")
        let without = try renderError(style, canRetry: false)
        #expect(Self.ink(withRetry) > Self.ink(without), "\(style) error row shows no Retry")
      }
    }

    @Test("the CLI composer grows with the same command output, mentions and indicators")
    func cliShowsSharedState() throws {
      for style in TranscriptStyle.allCases {
        let plain = try render(style, state: ComposerSamples.idle)
        let busy = try render(style, state: Self.busyState)
        try RenderSupport.write(busy, name: "composer-parity-\(style)")
        #expect(
          busy.size.height > plain.size.height + 60,
          "\(style) composer hides the shared state (\(plain.size.height) vs \(busy.size.height))")
        let phone = try render(style, state: Self.busyState, width: 393, layout: .compact)
        try RenderSupport.write(phone, name: "composer-parity-\(style)-compact")
      }
    }
  }
#endif
