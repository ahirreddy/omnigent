#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("The transcript column's gutters", .serialized)
  @MainActor
  struct TranscriptColumnTests {
    /// Where a row's content starts, from the leading edge of a 700 pt pane.
    private func contentStart(_ style: TranscriptStyle, _ layout: LayoutWidth) -> CGFloat {
      if style == .cli {
        return TranscriptTableCLIColumn(
          rowWidth: 700, points: TranscriptAppearance.defaultFontSize,
          layoutWidth: layout, maxWidth: .infinity, scale: 2
        ).leading
      }
      return TranscriptTableTextMetrics(width: 700, layoutWidth: layout, maxWidth: .infinity)
        .columnX
    }

    @Test("Resizing a chat inside a regular layout adapts its rail and keeps its editor")
    func splitChatWidths() async throws {
      let draft = "Keep this draft"
      let chat = ConversationScreen(
        state: ConversationViewState(
          header: TranscriptFixture.header, rows: TranscriptFixture.turns(4)),
        composer: ComposerViewState(), draft: ComposerDraft(.constant(draft)),
        showsInspector: .constant(false), mode: .constant(.chat),
        actions: ConversationActions(), composerActions: ComposerActions(send: {})
      ) { _ in NSView() }
      let window = transcriptScreen(
        { context in chat.makeView(in: context) }, width: 1280, height: 600)
      defer { window.close() }
      try await letOpeningEnd(window)
      let editor = try #require(
        window.allViews.compactMap { $0 as? NSTextView }.first { $0.isEditable })
      for (width, regular) in [(1280, true), (320, false), (520, false), (568, false), (880, true)]
      {
        window.window.setContentSize(CGSize(width: width, height: 600))
        window.host.layoutSubtreeIfNeeded()
        try await letTasksRun(window, milliseconds: 250)
        #expect(
          window.allViews.contains { $0 is TurnRailMacTicks.Document } == regular,
          "Turn rail at \(width) pt")
        #expect(window.allViews.contains { $0 === editor })
        #expect(editor.string == draft)
        let answer = try #require(
          window.allViews.compactMap { $0 as? TranscriptTableTextCell }
            .first { $0.message?.role == .answer })
        let gutter = regular ? Theme.Spacing.gutter : Theme.Spacing.compactGutter
        let column = min(Theme.transcriptWidth, answer.bounds.width - gutter * 2)
        #expect(abs(answer.contentFrame.width - column) <= 1, "Answer at \(width) pt")
        #expect(abs(answer.contentFrame.midX - answer.bounds.midX) <= 1)
        #expect(editor.bounds.width > column * 0.6 && editor.bounds.width <= column)
      }
    }

    @Test("CLI markers hang clear of the turn rail's ticks; where no rail shows, nothing moves")
    func railRoom() {
      let markers = TranscriptAppearance.defaultFontSize * 0.602 * Double(CLIMetrics.markerColumns)
      let regular = contentStart(.cli, .regular)
      #expect(regular - markers >= TurnRail.restingEdge + Theme.Spacing.extraSmall - 0.5)
      let compact = contentStart(.cli, .compact)
      #expect(abs(compact - (markers + Theme.Spacing.extraSmall)) <= 0.5, "\(compact)")
      #expect(abs(contentStart(.chat, .regular) - Theme.Spacing.gutter) <= 0.5)
    }
  }
#endif
