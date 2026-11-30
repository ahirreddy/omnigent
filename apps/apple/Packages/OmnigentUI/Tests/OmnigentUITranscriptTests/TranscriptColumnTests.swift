#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("The transcript column's gutters", .serialized)
  @MainActor
  struct TranscriptColumnTests {
    /// Where a row's content starts, from the leading edge of a 700 pt pane.
    private func contentStart(_ style: TranscriptStyle, _ layout: LayoutWidth) -> CGFloat {
      final class Recorder { var minX: CGFloat = -1 }
      let recorder = Recorder()
      let screen = transcriptScreen(
        Color.clear.frame(height: 10)
          .onGeometryChange(for: CGFloat.self) {
            $0.frame(in: .global).minX
          } action: {
            recorder.minX = $0
          }
          .transcriptColumn()
          .transcriptAppearance(TranscriptAppearance(style: style, contentWidth: .edgeToEdge)),
        layout: layout)
      defer { screen.close() }
      screen.settle()
      return recorder.minX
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
      ) { EmptyView() }
      let window = OffscreenWindow(AnyView(chat.layoutWidth(.regular)), width: 1280, height: 600)
      defer { window.close() }
      try await letOpeningEnd(window)
      let editor = try #require(
        window.allViews.compactMap { $0 as? NSTextView }.first { $0.isEditable })
      for (width, regular) in [(1280, true), (320, false), (520, false), (568, false), (880, true)]
      {
        window.window.setContentSize(CGSize(width: width, height: 600))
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
