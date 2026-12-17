#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents

  /// Layout passes can disagree by a point while resizing. Visibility should stay stable.
  @Suite("Decision surfaces in a window being resized", .serialized)
  @MainActor
  struct DecisionSurfaceGeometryTests {
    /// A card under a spacer of `above` points, in a scroll view over a bar.
    private struct Column {
      let surfaces: DecisionSurfaces
      let above: CGFloat
      let bar: CGFloat

      func makeView() -> NSView {
        let values = NativeViewContext().setting(\.decisionSurfaces, surfaces)
        let card = InlineDecisionReporter(
          SizedContent(NSView(), height: 200), id: "card", showsApprove: true, in: values)
        let column = NativeStack(views: [SizedContent(NSView(), height: above), card])
        let stack = NativeStack()
        stack.append(NativeScrollPane(content: column), share: 1)
        stack.append(NSView(), fixed: bar)
        return stack
      }
    }

    /// Stops a runaway layout before it can hang the test process.
    private final class BoundedHost: NativeSlot {
      static let limit = 100
      private(set) var layoutPasses = 0
      private(set) var gaveUp = false

      override func arrange(in rect: CGRect) {
        layoutPasses += 1
        if layoutPasses > Self.limit && !gaveUp {
          gaveUp = true
          content = nil
        }
        super.arrange(in: rect)
      }
    }

    @Test("Two requests above the dock of a window sized right after its first layout come to rest")
    func requestsAboveTheDockSettle() {
      HangTrace.isEnabled = true
      LoopProbe.sink = { _ in }
      defer {
        LoopProbe.sink = nil
        HangTrace.isEnabled = false
      }
      let pane = CGSize(width: 1_007, height: 775)
      let screen = OffscreenWindow(NSView(), width: pane.width, height: 100)
      defer { screen.close() }
      let host = BoundedHost(frame: .zero)
      host.content = GalleryConversation(
        state: PreviewData.shellConversation, composer: PreviewData.sessionComposer
      ).makeView()
      screen.window.contentView = host
      // Laid out in a window too short for it, which has its size before the run loop is back.
      host.layoutSubtreeIfNeeded()
      screen.window.setContentSize(pane)
      host.frame = CGRect(origin: .zero, size: pane)
      host.layoutSubtreeIfNeeded()
      screen.settle(2)
      #expect(!host.gaveUp, "layout was still running after \(host.layoutPasses) passes")
      let settled = HangTrace.tallies()
      screen.settle(0.5)
      #expect(
        HangTrace.tallies().count("decision visibility", since: settled) == 0,
        "the requests still change surface")
    }

    @Test("An inline question keeps its editor when the viewport or the draft changes")
    func inlineQuestionStaysMounted() async throws {
      let surfaces = DecisionSurfaces()
      let viewport = TranscriptTableViewport()
      let drafts = DecisionDrafts()
      var values = NativeViewContext()
      values.decisionSurfaces = surfaces
      values.transcriptTableViewport = viewport
      values.decisionDrafts = drafts
      values.answerSessionDirectory = AnswerSessionDirectory(loaded: { [] }, search: { _ in [] })
      values.conversationActions = GalleryActions.conversation
      let environment = TranscriptTableEnvironment()
      environment.values = values
      let question = PreviewData.claudeQuestion
      var state = PreviewData.conversation
      state.decisions = [question]
      let row = TranscriptTableRow(.footer(TranscriptTableFooter(decisions: state)))
      let cell = TranscriptTableFittedCell(environment: environment)
      let frame = CGRect(x: 0, y: 0, width: 820, height: 960)
      viewport.setFooter(frame)
      let screen = OffscreenWindow(cell, width: frame.width, height: frame.height)
      defer { screen.close() }
      cell.show(row, version: 1, width: frame.width)
      await screen.settleTasks()
      let editor = try #require(screen.allViews.compactMap { $0 as? AnswerSessionField }.first)
      #expect(surfaces.visibility.onScreen == [question.id])
      viewport.setFooter(frame.offsetBy(dx: 0, dy: 1))
      await screen.settleTasks()
      #expect(editor.isDescendant(of: cell))
      guard case .form(let fields) = question.kind else {
        Issue.record("Expected a question with form fields")
        return
      }
      let field = try #require(fields.first { $0.allowsCustom })
      try await checkOtherAnswer(
        editor, in: screen, draft: drafts.binding(question.id), field: field)
      #expect(editor.isDescendant(of: cell))
      viewport.setFooter(frame.offsetBy(dx: 0, dy: -frame.height))
      await screen.settleTasks()
      #expect(surfaces.visibility.onScreen.isEmpty)
      viewport.setFooter(frame)
      await screen.settleTasks()
      #expect(surfaces.visibility.onScreen == [question.id])
      #expect(editor.isDescendant(of: cell))
      #expect(try cancelButton(for: question.id, in: screen).isEnabled)
      values.conversationActions.respond = nil
      environment.values = values
      await screen.settleTasks()
      #expect(try !cancelButton(for: question.id, in: screen).isEnabled)
    }

    private func checkOtherAnswer(
      _ editor: AnswerSessionField, in screen: OffscreenWindow<NSView>,
      draft: NativeValue<FormDraft>, field: FormField
    ) async throws {
      try screen.click(editor)
      let input = try #require(screen.activeWindow.firstResponder as? NSTextView)
      #expect(input.isDescendant(of: editor))
      let initialAnswer = try #require(draft.value.custom[field.key])
      #expect(initialAnswer.isEmpty)
      try screen.type("Other")
      await screen.settleTasks()
      #expect(draft.value.custom[field.key] == "Other")
      #expect(screen.activeWindow.firstResponder === input)
    }

    private func cancelButton(for id: String, in screen: OffscreenWindow<NSView>) throws -> NSButton
    {
      try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "decision-cancel-\(id)"
        })
    }

    @Test("A card under the bar isn't on screen, and one above it is")
    func viewportEndsAtTheBar() {
      let surfaces = DecisionSurfaces()
      let screen = OffscreenWindow(
        Column(surfaces: surfaces, above: 20, bar: 100).makeView(), width: 400, height: 400)
      defer { screen.close() }
      screen.settle()
      #expect(surfaces.visibility.onScreen == ["card"])
      #expect(surfaces.visibility.approvable == ["card"])

      let covered = DecisionSurfaces()
      let coveredScreen = OffscreenWindow(
        Column(surfaces: covered, above: 305, bar: 100).makeView(), width: 400, height: 400)
      defer { coveredScreen.close() }
      coveredScreen.settle()
      #expect(covered.visibility.onScreen.isEmpty, "the bar covers all but a sliver of it")
    }

    @Test("A window resizing a point at a time updates nothing about a conversation's decisions")
    func resizingReportsNothing() {
      HangTrace.isEnabled = true
      LoopProbe.sink = { _ in }
      defer {
        LoopProbe.sink = nil
        HangTrace.isEnabled = false
      }
      var state = PreviewData.conversation
      state.decisions = [PreviewData.codexCommand]
      let screen = OffscreenWindow(
        GalleryConversation(state: state).makeView(), width: 800, height: 600)
      defer { screen.close() }
      screen.settle()
      let settled = HangTrace.tallies()
      for height: CGFloat in [601, 600, 601, 600, 601] {
        var frame = screen.window.frame
        frame.size.height = height
        screen.window.setFrame(frame, display: true)
        screen.settle(0.02)
      }
      #expect(HangTrace.tallies().count("decision visibility", since: settled) == 0)
    }
  }
#endif
