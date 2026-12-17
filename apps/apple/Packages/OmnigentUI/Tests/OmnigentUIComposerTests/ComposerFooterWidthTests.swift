#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// The Mac's row under the pill keeps one line as the pane narrows, until it can't.
  @MainActor
  @Suite("Composer footer widths", .serialized)
  struct ComposerFooterWidthTests {
    private let log = ComposerActionLog()

    /// Where the context line and the model menu sit in a composer this wide.
    private func frames(width: CGFloat) throws -> (context: CGRect, controls: CGRect) {
      var state = ComposerSamples.idle
      state.context?.host = "workspace-sandbox-440409769963544"
      let screen = OffscreenWindow(
        ComposerView(draft: .constant(""), state: state, actions: log.actions)
          .makeView(in: NativeViewContext().setting(\.composerLayoutStyle, .card)),
        width: width, height: 240)
      defer { screen.close() }
      return try screen.withAccessibilityTree {
        (
          try screen.accessibilityFrame("composer-context"),
          try screen.accessibilityFrame("composer-configuration")
        )
      }
    }

    @Test("A focus ring change leaves the editor at its new split width")
    func focusFeedback() throws {
      let enabled = Theme.Motion.isEnabled
      Theme.Motion.isEnabled = true
      defer { Theme.Motion.isEnabled = enabled }
      let screen = openComposer(ComposerScreenModel(state: ComposerSamples.idle), log.actions)
      defer { screen.close() }
      let editor = try #require(screen.textView)
      let pill = try #require(screen.allViews.compactMap { $0 as? ComposerPillLayout }.first)
      let original = pill.frame.width
      _ = screen.window.makeFirstResponder(nil)
      screen.window.setContentSize(.init(width: 240, height: 400))
      screen.focusEditor()
      screen.host.layoutSubtreeIfNeeded()
      let resized = pill.frame
      #expect(resized.width > 0 && resized.width < original && resized.width <= 240)
      #expect(screen.window.firstResponder === editor)
      #expect(pill.layer?.animation(forKey: "bounds") == nil)
      screen.settle()
      #expect(pill.frame == resized)
    }

    @Test("A narrow pane shortens where it runs and keeps the controls on its line")
    func narrowKeepsOneRow() throws {
      let wide = try frames(width: 900)
      #expect(abs(wide.context.midY - wide.controls.midY) < 4, "one row")
      let narrow = try frames(width: 520)
      #expect(abs(narrow.context.midY - narrow.controls.midY) < 4, "still one row")
      #expect(narrow.context.width < wide.context.width, "the context line gives way")
    }

    @Test("A split gives the model and permissions a full row before shortening the model")
    func fullModelInSplit() throws {
      var state = ComposerSamples.idle
      let name = "example.provider.long-context-reasoning-model"
      state.configuration?.selectedModelId = name
      state.configuration?.usesModelReport = true
      state.configuration?.baseModel = name
      var context = NativeViewContext()
      context.composerLayoutStyle = .card
      context.layoutWidth = .compact
      let screen = OffscreenWindow(
        ComposerView(draft: .constant(""), state: state, actions: log.actions).makeView(
          in: context),
        width: 574, height: 300)
      defer { screen.close() }
      let button = try #require(screen.allViews.compactMap { $0 as? MacConfigurationButton }.first)
      let labels = button.subviews.compactMap { $0 as? NSTextField }
      let model = try #require(labels.first { $0.stringValue == name })
      let effort = try #require(labels.first { $0.stringValue == "High (configured)" })
      for width: CGFloat in [574, 900, 574] {
        screen.window.setContentSize(.init(width: width, height: 300))
        screen.settle()
        let fullWidth = try #require(model.cell?.cellSize.width)
        #expect(model.frame.width >= fullWidth)
        #expect(effort.frame.width >= effort.intrinsicContentSize.width)
        try screen.withAccessibilityTree {
          let host = try screen.accessibilityFrame("composer-context")
          let config = try screen.accessibilityFrame("composer-configuration")
          let approval = try screen.accessibilityFrame("composer-approval-mode")
          #expect(config.maxX <= approval.minX && approval.maxX <= width)
          #expect(abs(config.midY - approval.midY) < 4)
          if width < 600 {
            #expect(host.maxY <= config.minY)
          } else {
            #expect(abs(host.midY - config.midY) < 4)
          }
        }
      }
    }

    @Test(
      "In a split pane the draft and running-session controls stay within reach",
      arguments: [220, 320, 520])
    func runningSplit(width: Int) async throws {
      var state = ComposerSamples.running
      state.queue = []
      state.configuration?.selectedModelId = "long-context-reasoning-model"
      state.tray?.indicators = .init(
        backgroundTasks: 3, goal: ComposerGoal(objective: "Finish the review", status: "active"))
      var actions = log.actions
      actions.extras.isPlanOn = true
      let model = ComposerScreenModel(state: state)
      let screen = OffscreenWindow(
        ComposerView(
          draft: NativeValue(get: { model.draft }, set: { model.draft = $0 }),
          state: state, actions: actions
        )
        .makeView(in: NativeViewContext().setting(\.composerLayoutStyle, .card)),
        width: CGFloat(width), height: 340)
      defer { screen.close() }
      let editor = try #require(screen.textView)
      let emptyWidth = editor.visibleRect.width
      model.draft = "Keep working on the review"
      await screen.settleTasks()
      #expect(abs(editor.visibleRect.width - emptyWidth) < 1)
      #expect(editor.visibleRect.width >= 64, "The draft has room for a word")
      try screen.withAccessibilityTree {
        for id in [
          "composer-add", "composer-stop", "composer-send", "composer-mic",
          "composer-context", "composer-goal", "composer-plan-mode", "composer-configuration",
          "composer-approval-mode", "composer-context-usage",
        ] {
          let frame = try screen.accessibilityFrame(id)
          #expect(
            frame.width > 0 && frame.minX >= -1 && frame.maxX <= CGFloat(width) + 1,
            "\(id) at \(width) pt: \(frame)")
        }
      }
      model.draft = ""
      await screen.settleTasks()
      #expect(screen.textView === editor)
      #expect(abs(editor.visibleRect.width - emptyWidth) < 1)
    }

    @Test("New session agent, model and effort menus fit in a narrow split")
    func startMenusFit() throws {
      let screen = OffscreenWindow(
        ComposerView(
          draft: .constant("Start a review"), state: ComposerSamples.start, actions: log.actions
        )
        .makeView(in: NativeViewContext().setting(\.composerLayoutStyle, .card)),
        width: 220, height: 360)
      defer { screen.close() }
      try screen.withAccessibilityTree {
        for id in [
          "composer-configuration", "composer-model-menu", "composer-effort-menu", "composer-send",
        ] {
          let frame = try screen.accessibilityFrame(id)
          #expect(
            frame.width > 0 && frame.minX >= -1 && frame.maxX <= 221, "\(id) at 220 pt: \(frame)")
        }
      }
    }

    @Test("Resizing preserves the editor, caret and draft, and Send remains clickable")
    func resizeWhileEditing() async throws {
      var state = ComposerSamples.running
      state.queue = []
      let model = ComposerScreenModel(draft: "draft", state: state)
      let screen = OffscreenWindow(
        ComposerView(
          draft: NativeValue(get: { model.draft }, set: { model.draft = $0 }),
          state: state, actions: log.actions
        )
        .makeView(in: NativeViewContext().setting(\.composerLayoutStyle, .card)),
        width: 800, height: 360)
      defer { screen.close() }
      screen.focusEditor()
      let editor = try #require(screen.textView)
      editor.setSelectedRange(NSRange(location: 2, length: 0))
      screen.window.setContentSize(NSSize(width: 220, height: 360))
      screen.settle()
      #expect(screen.window.firstResponder === editor)
      #expect(editor.selectedRange().location == 2)
      try screen.type("X")
      #expect(model.draft == "drXaft")
      await screen.settleTasks()
      try screen.clickElement("composer-send")
      #expect(log.events == ["send"])
    }

    @Test("A very narrow pane puts where it runs on its own line, the controls under it")
    func veryNarrowStacks() throws {
      let stacked = try frames(width: 300)
      #expect(stacked.context.maxY <= stacked.controls.minY + 1)
      #expect(abs(stacked.context.minX - stacked.controls.minX) < 12, "both from the left")
    }
  }
#endif
