#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing
  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension MacInboxTableTests {
    @Test(
      "Native comments expose the file, a trimmed code line and selectable text",
      arguments: [InterfaceDirection.leftToRight, .rightToLeft])
    func comment(direction: InterfaceDirection) async throws {
      let bed = try InboxTestBed()
      var item = bed.item("note", kind: .comment)
      item.comment = InboxComment(
        author: "Reviewer", path: "Notes.md", anchor: "  A line of code\n", body: "Please clarify")
      let model = InboxModel(InboxViewState(items: [item]))
      let screen = OffscreenWindow(
        model.makeView(actions: bed.actions, store: bed.store, direction: direction),
        width: 770, height: 800)
      defer { screen.close() }
      let cell = try #require(screen.allViews.compactMap { $0 as? MacInboxTextCell }.first)
      let fields = screen.allViews.compactMap { $0 as? NSTextField }.filter {
        $0.isDescendant(of: cell)
      }
      let heading = try #require(
        fields.first { $0.stringValue == "Reviewer commented on Notes.md" })
      let anchor = try #require(fields.first { $0.stringValue == "A line of code" })
      let text = try #require(fields.first { $0.stringValue == "Please clarify" })
      #expect(
        [heading, anchor, text].allSatisfy {
          $0.alignment == (direction == .leftToRight ? .left : .right)
        })
      #expect(text.isSelectable && !text.isEditable && anchor.maximumNumberOfLines == 1)
      #expect(heading.frame.maxY < anchor.frame.minY && anchor.frame.maxY < text.frame.minY)
      #expect(cell.menu?.items.map(\.title) == ["Open file", "Mark as read"])
      try screen.clickElement("inbox-open-note")
      try screen.clickElement("inbox-mark-read-note")
      #expect(bed.log.entries == ["open note", "read note"])
      text.selectText(nil)
      let editor = try #require(text.currentEditor())
      let selection = NSRange(location: 1, length: 3)
      editor.selectedRange = selection
      model.state.items[0].isUnread = false
      await screen.settleTasks()
      #expect(text.currentEditor() === editor && editor.selectedRange == selection)
      #expect(cell.menu?.items.map(\.title) == ["Open file"])
      let initial = cell.bounds.height
      model.state.items[0].comment?.anchor = nil
      model.state.items[0].comment?.body = String(repeating: "A longer response. ", count: 30)
      await screen.settleTasks()
      let expanded = cell.bounds.height
      #expect(expanded > initial && anchor.isHidden)
      #expect(text.stringValue == model.state.items[0].comment?.body)
      screen.window.setContentSize(CGSize(width: 450, height: 800))
      await screen.settleTasks()
      #expect(cell.bounds.height > expanded)
      model.state.items[0] = item
      await screen.settleTasks()
      #expect(cell.bounds.height == initial && !anchor.isHidden)
    }

    @Test("An incomplete request can open the session and yields to its incoming decision")
    func pendingRequest() throws {
      let bed = try InboxTestBed()
      let item = bed.item("request", kind: .approval)
      let model = InboxModel(InboxViewState(items: [item]))
      let screen = OffscreenWindow(
        model.makeView(actions: bed.actions, store: bed.store),
        width: 670, height: 760)
      defer { screen.close() }
      let cell = try #require(screen.allViews.compactMap { $0 as? MacInboxTextCell }.first)
      let notice = try #require(
        screen.allViews.compactMap { $0 as? NSTextField }
          .first { $0.isDescendant(of: cell) && !$0.isHidden })
      #expect(!notice.isSelectable && notice.stringValue.contains("Details are not available yet."))
      #expect(cell.menu?.items.map(\.title) == ["Open session", "Mark as read"])
      try screen.press(keyCode: 36, characters: "\r", modifiers: .command)
      #expect(bed.log.entries.isEmpty)
      try screen.clickElement("inbox-open-request")
      model.state.items[0].decision = bed.approval("decision")
      screen.settle()
      #expect(!screen.allViews.contains { $0 is MacInboxTextCell })
      #expect(screen.allViews.contains { $0 is MacInboxApprovalCell })
      try screen.press(keyCode: 36, characters: "\r", modifiers: .command)
      #expect(
        bed.log.entries == ["open request", "respond decision \(DecisionResponse.approve.summary)"])
    }
  }
#endif
