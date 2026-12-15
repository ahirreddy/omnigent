#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Conversation chrome", .serialized)
  @MainActor
  struct TranscriptChromeTests {
    private let session = SessionSummary(id: "s", title: "Old title")

    init() {
      SystemSideEffects.reset()
    }

    @Test("The origin bar names the relation and opens that session, titled or not")
    func originBar() throws {
      let relations: [(SessionOriginBar.Relation, String)] = [
        (.createdBy, "Created by"), (.subagentOf, "Sub-agent of"), (.sideChatOf, "Side chat of"),
      ]
      for (relation, label) in relations {
        var opened: [String] = []
        let bar = transcriptScreen(
          { context in
            SessionOriginBar(
              relation: relation, origin: CreatingSession(id: "o", title: "Parent"),
              open: { opened.append($0) }
            ).makeView(in: context)
          })
        defer { bar.close() }
        #expect(try bar.shows(label))
        #expect(try bar.shows("Parent"))
        #expect(!relation.help.isEmpty && !relation.identifier.isEmpty)
        try bar.clickControl(at: 0)
        #expect(opened == ["o"])
      }
      let untitled = transcriptScreen(
        { context in
          SessionOriginBar(
            relation: .createdBy, origin: CreatingSession(id: "o", title: nil), open: { _ in }
          ).makeView(in: context)
        })
      defer { untitled.close() }
      #expect(try untitled.shows("another session"))
    }

    private func dialogs(_ actions: SessionListActions, branch: String? = nil) -> OffscreenWindow<
      NSView
    > {
      transcriptScreen { context in
        let buttons = NativeStack(.vertical)
        for title in ["Rename", "Delete", "Leave", "Stop"] {
          buttons.append(
            ContentAction(title, in: context) {
              SessionMenuDialogs(
                renaming: .local(title == "Rename" ? session : nil),
                renameText: .local("  New title  "),
                confirmingDelete: .local(title == "Delete" ? session : nil),
                confirmingLeave: .local(title == "Leave" ? session : nil),
                confirmingStop: .local(title == "Stop" ? session : nil),
                actions: actions, branch: branch
              ).present(in: context)
            })
        }
        return buttons
      }
    }

    @Test("Delete and Leave ask first, and do it on confirmation")
    func confirmations() throws {
      SystemSideEffects.answer(alert: .alertSecondButtonReturn)
      let log = HostLog()
      var actions = SessionListActions()
      actions.delete = { log.add("delete \($0.id)") }
      actions.leave = { log.add("leave \($0.id)") }
      actions.stop = { log.add("stop \($0.id)") }
      let screen = dialogs(actions)
      defer { screen.close() }
      try screen.clickControl(at: 1)
      #expect(
        SystemSideEffects.record.alertMessages.contains { $0.contains("Delete this session?") })
      #expect(log.entries == ["delete s"])
      try screen.clickControl(at: 2)
      #expect(
        SystemSideEffects.record.alertMessages.contains { $0.contains("Leave this session?") })
      #expect(log.entries == ["delete s", "leave s"])
      try screen.clickControl(at: 3)
      #expect(log.entries == ["delete s", "leave s", "stop s"])
    }

    @Test("A session with a branch offers to delete it too, in a sheet")
    func deleteWithBranch() throws {
      var deleted: [Bool] = []
      var actions = SessionListActions()
      actions.deleteWithBranch = { _, withBranch in deleted.append(withBranch) }
      let screen = dialogs(actions, branch: "feature/x")
      defer { screen.close() }
      try screen.clickControl(at: 1)
      #expect(screen.window.attachedSheet != nil)
      #expect(try screen.shows("feature/x"))
      // A click doesn't reach a default button's AppKit view here; Return is its other way in.
      try screen.press(keyCode: 36, characters: "\r")
      #expect(deleted.count == 1)
      #expect(screen.window.attachedSheet == nil)
    }

    @Test("Rename saves the trimmed title")
    func rename() throws {
      var renamed: [String] = []
      var actions = SessionListActions()
      actions.rename = { _, title in renamed.append(title) }
      let screen = dialogs(actions)
      defer { screen.close() }
      try screen.clickControl(at: 0)
      #expect(renamed == ["New title"])
    }

    @Test("The view mode switch changes mode, and the compact menu lists both")
    func viewModes() throws {
      #expect(SessionViewMode.chat.title == "Chat")
      #expect(SessionViewMode.terminal.title == "Terminal")
      #expect(SessionViewMode.chat.systemImage != SessionViewMode.terminal.systemImage)

      var changes: [SessionViewMode] = []
      let mode = NativeValue<SessionViewMode>(
        get: { changes.last ?? .chat }, set: { changes.append($0) })
      let screen = transcriptScreen { context in
        ViewModePicker(mode: mode, status: .ready).makeView(in: context)
      }
      defer { screen.close() }
      try screen.click(
        #require(screen.visibleTranscriptButton(TabViewModeSwitch.identifier(.terminal))))
      #expect(changes == [.terminal])
      let menu = NSMenu()
      MacTabMenu.append(CompactViewModeItems(mode: mode).entries, to: menu)
      #expect(menu.items.map(\.title) == ["Chat", "Terminal"])
      try screen.choose("Chat", in: menu)
      #expect(changes == [.terminal, .chat])
    }

    @Test("The compact panel menu lists each tab, opening the panel on it")
    func compactPanelItems() throws {
      var shown: [InspectorTab] = []
      let labels = InspectorTabLabels(state: PreviewData.conversation, slots: WorkspaceSlots())
      let screen = transcriptScreen { context in
        contentMenu("Panel", in: context) {
          CompactPanelItems(labels: labels) { shown.append($0) }.entries
        }
      }
      defer { screen.close() }
      let menu = try screen.openMenu(CGPoint(x: 30, y: 25))
      #expect(menu.items.map(\.title) == labels.tabs.map { labels.label(for: $0) })
      try screen.choose(labels.label(for: try #require(labels.tabs.first)), in: menu)
      #expect(shown == [try #require(labels.tabs.first)])
    }

    @Test("The session menu button opens its actions")
    func sessionMenuButton() throws {
      var ran = 0
      let screen = transcriptScreen { context in
        SessionActionsButton { [.action(.init(title: "Pin") { ran += 1 })] }.makeView(in: context)
      }
      defer { screen.close() }
      let frame = try #require(screen.controlFrames.first)
      let menu = try screen.openMenu(CGPoint(x: frame.midX, y: frame.midY))
      try screen.choose("Pin", in: menu)
      #expect(ran == 1)
    }

    private func replyHost(
      reply: @escaping @MainActor (String) -> Void, ask: (@MainActor (String) -> Void)?
    )
      -> OffscreenWindow<NSView>
    {
      transcriptScreen { context in
        selectionHost(
          insets: .init(top: 65, leading: 20, trailing: 20), reply: reply, ask: ask, in: context,
          text: contentLabel("Selectable words here", font: context.font(.body), selectable: true))
      }
    }

    @Test("Selecting text offers Reply and Ask, each acting on the selection and clearing it")
    func selectionPopup() async throws {
      let log = HostLog()
      let screen = replyHost(reply: { log.add("reply \($0)") }, ask: { log.add("ask \($0)") })
      defer { screen.close() }
      #expect(try !screen.shows("Reply"))
      try screen.click(CGPoint(x: 30, y: 75), clickCount: 2)
      try await announceSelection(screen)
      #expect(try screen.shows("Reply"))
      #expect(try screen.shows("Ask in side chat"))
      try screen.clickControl(at: 0)
      #expect(log.entries.first?.hasPrefix("reply ") == true)
      try await letTasksRun(screen)
      #expect(try !screen.shows("Ask in side chat"))
      #expect(try screen.shows("Selectable words here"))
    }

    @Test("Without a side chat only Reply shows, and without Reply nothing does")
    func selectionPopupHosts() async throws {
      let replyOnly = replyHost(reply: { _ in }, ask: nil)
      defer { replyOnly.close() }
      try replyOnly.click(CGPoint(x: 30, y: 75), clickCount: 2)
      try await announceSelection(replyOnly)
      #expect(try replyOnly.shows("Reply"))
      #expect(try !replyOnly.shows("Ask in side chat"))

      // A click elsewhere ends the selection, and the popup goes with it.
      replyOnly.window.makeFirstResponder(nil)
      try await announceSelection(replyOnly)
      #expect(try !replyOnly.shows("Reply"))
      #expect(try replyOnly.shows("Selectable words here"))
    }
  }

  extension TranscriptChromeTests {
    @Test("Ask in side chat asks about the selected words, and the popup goes")
    func selectionPopupAsks() async throws {
      let log = HostLog()
      let screen = replyHost(reply: { log.add("reply \($0)") }, ask: { log.add("ask \($0)") })
      defer { screen.close() }
      try screen.click(CGPoint(x: 30, y: 75), clickCount: 2)
      try await announceSelection(screen)
      #expect(try screen.shows("Ask in side chat"))
      // Reply, then Ask in side chat beside it.
      try screen.clickControl(at: 1)
      #expect(log.entries == ["ask Selectable"])
      try await letTasksRun(screen)
      #expect(try !screen.shows("Ask in side chat"))
      #expect(try !screen.shows("Reply"))
    }

    private static let longMessage = """
      Characteristically deliberate paragraphs wrapping across several lines demonstrate where \
      selection popups belong: immediately above whichever words somebody highlighted, however \
      far down the transcript those highlighted words happen to appear.
      """

    /// A message `top` points down a scrolling transcript, and its selectable text's frame.
    private func longMessageHost(top: CGFloat) throws -> (OffscreenWindow<NSView>, CGRect) {
      let screen = transcriptScreen(
        { context in
          selectionHost(
            insets: .init(top: top, leading: 60, trailing: 60), reply: { _ in }, ask: { _ in },
            in: context,
            text: contentLabel(Self.longMessage, font: context.font(.body), selectable: true))
        },
        width: 460, height: 420)
      restKeyboard(screen)
      let selectable = screen.allViews.compactMap { $0 as? NSTextField }.first(
        where: \.isSelectable)
      let field = try #require(selectable)
      return (screen, field.convert(field.bounds, to: screen.host))
    }

    /// The popup's frame: the host has no other controls.
    private func popupFrame(in screen: OffscreenWindow<NSView>) throws -> CGRect {
      let union = screen.controlFrames.reduce(CGRect?.none) { popup, frame in
        popup?.union(frame) ?? frame
      }
      return try #require(union, "no popup")
    }

    /// Double-clicks the word at `point`; returns the popup's frame and the selected range.
    private func select(_ point: CGPoint, in screen: OffscreenWindow<NSView>) async throws
      -> (popup: CGRect, range: NSRange)
    {
      try screen.click(point, clickCount: 2)
      try await announceSelection(screen)
      let editor = try #require(screen.window.firstResponder as? NSTextView)
      let word = try #require(Range(editor.selectedRange(), in: editor.string))
      #expect(!editor.string[word].contains(" "), "one word: \(editor.string[word])")
      #expect(editor.textLayoutManager != nil, "the field editor stays on TextKit 2")
      return (try popupFrame(in: screen), editor.selectedRange())
    }

    /// Expects `popup` centered just above (or below) the word under `point`.
    private func expectNext(
      _ popup: CGRect, to point: CGPoint, in text: CGRect, below: Bool = false,
      sourceLocation: SourceLocation = #_sourceLocation
    ) {
      let detail = "popup \(popup), word at \(point), text \(text)"
      #expect(abs(popup.midX - point.x) < 80, "centered: \(detail)", sourceLocation: sourceLocation)
      let isNext =
        below
        ? popup.minY > point.y && popup.minY < point.y + 36
        : popup.maxY < point.y && popup.maxY > point.y - 36
      #expect(isNext, "\(below ? "below" : "above"): \(detail)", sourceLocation: sourceLocation)
    }

    @Test("The popup sits just above the selected word, follows it, and goes below near the top")
    func selectionPopupPlacement() async throws {
      let (screen, field) = try longMessageHost(top: 140)
      defer { screen.close() }
      // A word on a middle line, then one on the first line: the popup centers just above each.
      let middle = CGPoint(x: field.midX, y: field.midY)
      let first = CGPoint(x: field.midX, y: field.minY + 8)
      let selected = try await select(middle, in: screen)
      expectNext(selected.popup, to: middle, in: field)
      expectNext(try await select(first, in: screen).popup, to: first, in: field)

      // The selection changing with no click or key, as a drag does, moves the popup too.
      let editor = try #require(screen.window.firstResponder as? NSTextView)
      editor.setSelectedRange(selected.range)
      try await letTasksRun(screen)
      expectNext(try popupFrame(in: screen), to: middle, in: field)

      // With no room above the selection, the popup goes just below it.
      let (top, topField) = try longMessageHost(top: 12)
      defer { top.close() }
      let point = CGPoint(x: topField.midX, y: topField.minY + 8)
      expectNext(try await select(point, in: top).popup, to: point, in: topField, below: true)
    }
  }
#endif
