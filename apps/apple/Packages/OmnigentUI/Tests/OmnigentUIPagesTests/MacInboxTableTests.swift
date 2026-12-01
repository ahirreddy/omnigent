#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import SwiftUI
  import Testing
  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor @Observable private final class InboxModel {
    var state: InboxViewState
    init(_ state: InboxViewState) { self.state = state }
  }

  private struct InboxScene: View {
    let model: InboxModel
    let actions: InboxActions
    var body: some View { InboxView(state: model.state, actions: actions) }
  }

  @MainActor @Suite(.serialized) struct MacInboxTableTests {
    @Test("Reused Inbox rows expose and operate on the item currently displayed")
    func recycle() throws {
      let bed = try InboxTestBed()
      let items = (0..<200).map { bed.item("row-\($0)", age: Double(5 + $0)) }
      let screen = bed.screen(items: items)
      defer { screen.close() }
      let table = try #require(screen.list)
      table.scrollRowToVisible(table.numberOfRows - 1)
      screen.settle()
      let buttons = screen.allViews.compactMap { $0 as? MacInboxSummaryButton }
      #expect(buttons.count < 32)
      let last = try #require(buttons.first { $0.itemID == "row-199" })
      #expect(last.accessibilityLabel()?.contains("Title row-199") == true)
      let read = try #require(last.menu?.items.first { $0.title == "Mark as read" })
      #expect(NSApp.sendAction(try #require(read.action), to: read.target, from: read))
      #expect(bed.log.entries == ["read row-199"])
      try screen.click(last)
      screen.settle()
      try screen.press(keyCode: 36, characters: "\r")
      #expect(bed.log.entries.last == "open row-199")
    }

    @Test("Command-Return approves the selected direct approval and leaves ordinary updates alone")
    func approveFromList() throws {
      let bed = try InboxTestBed()
      let screen = bed.screen(items: [
        bed.item("decision", kind: .approval, age: 10, decision: bed.approval("decision")),
        bed.item("notice", age: 20),
      ])
      defer { screen.close() }
      try screen.press(keyCode: 36, characters: "\r", modifiers: .command)
      #expect(bed.log.entries == ["respond decision \(DecisionResponse.approve.summary)"])
      try screen.press(keyCode: 125, characters: "\u{F701}")
      try screen.press(keyCode: 36, characters: "\r", modifiers: .command)
      #expect(bed.log.entries.count == 1)
    }

    @Test("A live refresh preserves the active reply editor and its draft")
    func refreshedDraft() throws {
      let bed = try InboxTestBed()
      var message = bed.item("selected")
      message.canReply = true
      var state = InboxViewState(items: [message, bed.item("other", age: 90)])
      state.now = bed.now
      let model = InboxModel(state)
      let screen = OffscreenWindow(
        InboxScene(model: model, actions: bed.actions).defaultAppStorage(bed.store),
        width: 820, height: 700)
      defer { screen.close() }
      let reply = try #require(
        screen.textFields.first { $0.placeholderString == "Reply to Title selected" })
      try screen.replaceText(in: reply, with: "Please jk/")
      let responder = try #require(reply.currentEditor())
      #expect(screen.window.firstResponder === responder)
      #expect(reply.stringValue == "Please jk/")
      model.state.items[1].preview = "Changed"
      model.state.items.insert(bed.item("earlier", age: 1), at: 0)
      screen.settle()
      #expect(screen.window.firstResponder === responder)
      try screen.type(" review")
      try screen.press(keyCode: 36, characters: "\r", modifiers: .command)
      #expect(bed.log.entries == ["reply selected [Please jk/ review]"])
    }

    @Test("A newer item preserves the visible summary and the reader's offset")
    func arrival() throws {
      let bed = try InboxTestBed()
      let items = (0..<180).map { bed.item("row-\($0)", age: Double(8 + $0)) }
      var state = InboxViewState(items: items)
      state.now = bed.now
      let model = InboxModel(state)
      let screen = OffscreenWindow(
        InboxScene(model: model, actions: bed.actions).defaultAppStorage(bed.store), width: 840,
        height: 570)
      defer { screen.close() }
      let table = try #require(screen.list)
      table.scrollRowToVisible(114)
      screen.settle()
      let visible = table.rows(in: table.visibleRect)
      let index = visible.location + 1
      let button = try #require(
        table.view(atColumn: 0, row: index, makeIfNecessary: false) as? MacInboxSummaryButton)
      let id = try #require(button.itemID)
      let original = table.rect(ofRow: index).minY - table.visibleRect.minY
      model.state.items.insert(bed.item("incoming", age: 1), at: 0)
      screen.settle()
      let moved = try #require(
        screen.allViews.compactMap { $0 as? MacInboxSummaryButton }.first { $0.itemID == id })
      let newIndex = table.row(for: moved)
      #expect(abs(table.rect(ofRow: newIndex).minY - table.visibleRect.minY - original) < 1)
    }
  }
#endif
