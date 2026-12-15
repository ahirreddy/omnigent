import Foundation
import Testing

@testable import OmnigentUIComponents

@Suite("Messages sent to other sessions")
struct OutboundSessionMessageTests {
  func entry(
    tool: String = "sys_session_message",
    arguments: String = #"{"session_id":"target","message":"First line\nSecond line"}"#,
    receipt: String? = nil
  ) -> ToolEntry {
    let call = Row(
      id: "send", role: .tool,
      activity: Activity(
        kind: .toolCall, title: tool,
        details: [.init(id: "session-message-input", title: "Session message", text: arguments)]),
      callId: "send", responseId: "r")
    let result = receipt.map { payload in
      Row(
        id: "done", role: .tool,
        activity: Activity(
          kind: .toolResult, title: "Output",
          details: [.init(id: "session-message-receipt", title: "Session message", text: payload)]),
        callId: "send", responseId: "r")
    }
    return ToolEntry(call: call, result: result)
  }

  @Test("A boolean acknowledgement, refusal and transport error carry distinct outcomes")
  func delivery() throws {
    let accepted = try #require(
      OutboundSessionMessage(
        entry: entry(tool: "mcp__omnigent__sys_session_message", receipt: #"{"queued":false}"#)))
    #expect(
      accepted.status == .sent && accepted.body == "First line\nSecond line"
        && accepted.recipient == "target")
    let refused = try #require(
      OutboundSessionMessage(
        entry: entry(receipt: #"{"denied":true,"reason":"Policy refused delivery"}"#)))
    #expect(refused.status == .refused && refused.error == "Policy refused delivery")
    let uncertain = try #require(
      OutboundSessionMessage(entry: entry(receipt: #"{"error":"Disconnected","queued":true}"#)))
    #expect(uncertain.status == .unconfirmed && uncertain.error == "Disconnected")
    #expect(
      OutboundSessionMessage(entry: entry(receipt: #"{"queued":"false"}"#))?.status == .unconfirmed)
    #expect(OutboundSessionMessage(entry: entry(tool: "mcp__other__sys_session_message")) == nil)
    #expect(OutboundSessionMessage(entry: entry(tool: "sys_session_send")) == nil)
  }

  @Test("Independent creates report the first task's own acknowledgement")
  func creates() {
    let input = #"{"placement":"same_host","message":"Inspect the build"}"#
    let accepted = entry(
      tool: "sys_session_create", arguments: input, receipt: #"{"conversation_id":"created"}"#)
    #expect(OutboundSessionMessage(entry: accepted)?.recipient == "created")
    #expect(OutboundSessionMessage(entry: accepted)?.status == .sent)
    let refused = entry(
      tool: "sys_session_create", arguments: input,
      receipt: #"{"conversation_id":"created","initial_message":{"delivery":"refused"}}"#)
    #expect(OutboundSessionMessage(entry: refused)?.status == .refused)
    let child = entry(
      tool: "sys_session_create", arguments: #"{"placement":"child","message":"Work"}"#,
      receipt: #"{"conversation_id":"nested"}"#)
    #expect(OutboundSessionMessage(entry: child) == nil)
    #expect(
      OutboundSessionMessage(entry: entry(tool: "sys_session_create", arguments: input)) == nil)
  }

  @Test("An unfinished live send stays visible after the turn closes and after reloading")
  func liveAndHistory() throws {
    let call = try #require(entry().call)
    var presentation = ToolRunPresentation()
    func outcome(_ segments: [TurnSegment]) -> OutboundSessionMessage.Status? {
      guard case .item(.toolFragment(.execution(let entry))) = segments.first else { return nil }
      return OutboundSessionMessage(entry: entry)?.status
    }
    #expect(
      outcome(presentation.segments(for: [call], timestamps: [:], isRunning: true)) == .sending)
    #expect(
      outcome(
        presentation.segments(for: [call], timestamps: [:], isRunning: true, closesLastTurn: true))
        == .unconfirmed)
    let rows = [call, Row(id: "reply", role: .assistant, text: "Finished", responseId: "r")]
    var cold = ToolRunPresentation()
    #expect(outcome(cold.segments(for: rows, timestamps: [:], isRunning: false)) == .unconfirmed)
  }
}

#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  @testable import OmnigentUITestSupport

  extension OutboundSessionMessageTests {
    @MainActor
    @Test("An uncertain send in a split shows its delivery outcome and still opens its details")
    func uncertainSendInSplit() throws {
      var entry = entry(receipt: #"{"error":"Connection closed before acknowledgement"}"#)
      entry.call?.createdAt = Date(timeIntervalSince1970: 1_700_000_000)
      entry.result?.createdAt = entry.call?.createdAt?.addingTimeInterval(13)
      let message = try #require(OutboundSessionMessage(entry: entry))
      let log = HostLog()
      var actions = ConversationActions(openSession: { log.add($0) })
      actions.sessionTitle = { _ in "Review release notes before merging the documentation updates"
      }
      let row = OutboundSessionMessageRow(entry: entry, message: message)
      func height(_ width: CGFloat) throws -> CGFloat {
        let rendered = try RenderSupport.render(width: width, scheme: .light, layout: .regular) {
          row.makeView(in: $0.setting(\.conversationActions, actions))
        }
        try RenderSupport.write(rendered, name: "uncertain-send-\(Int(width))")
        return rendered.image.size.height
      }
      let oneLine = try height(640)
      #expect(try height(144) <= 4 * oneLine)
      #expect(try height(240) <= 3 * oneLine)

      let screen = transcriptScreen(row.makeView, actions: actions, width: 144, height: 160)
      defer { screen.close() }
      #expect(screen.controlFrames.count == 2)
      try screen.clickControl(at: 0)
      #expect(log.entries == ["target"])
      #expect(try !screen.shows("Second line"))
      try screen.clickControl(at: 1)
      #expect(try screen.shows("Connection closed before acknowledgement"))
      #expect(try screen.shows("Second line"))
      #expect(log.entries == ["target"])

    }
  }
#endif

#if os(macOS) || os(iOS)
  import OmnigentPlatform
  #if os(iOS)
    @testable import OmnigentUITestSupport
    import UIKit
  #endif

  extension OutboundSessionMessageTests {
    func nativeRow(_ entry: ToolEntry, live: Bool = false) -> TranscriptTableRow {
      let item: TranscriptItem =
        live ? .toolFragment(.execution(entry)) : .tools(id: entry.id, entries: [entry])
      return TranscriptTableRow(
        .segment(.init(segment: .item(item), decorations: [:], duration: nil)))
    }

    @Test(
      "Direct sends in every delivery state and independent initial messages use the native card"
    )
    func nativeAcknowledgement() {
      let send = entry(receipt: #"{"queued":true}"#)
      for live in [false, true] {
        #expect(nativeRow(send, live: live).nativeToolKind == .sentMessage)
        #expect(nativeRow(entry(), live: live).nativeToolKind == .sentMessage)
        #expect(
          nativeRow(entry(receipt: #"{"denied":true}"#), live: live).nativeToolKind == .sentMessage)
        #expect(
          nativeRow(entry(receipt: #"{"error":"Disconnected"}"#), live: live).nativeToolKind
            == .sentMessage)
      }
      #expect(nativeRow(entry(tool: "sys_session_create")).nativeToolKind != .sentMessage)
      let initial = entry(
        tool: "sys_session_create", arguments: #"{"placement":"same_host","message":"Inspect"}"#,
        receipt: #"{"conversation_id":"sibling"}"#)
      #expect(nativeRow(initial).nativeToolKind == .sentMessage)
    }

    @MainActor
    @Test(
      "A native sent card separates recipient navigation from the persisted Markdown disclosure")
    func nativeSentControls() throws {
      let row = nativeRow(entry(receipt: #"{"queued":false}"#))
      let environment = TranscriptTableEnvironment()
      var opened: [String] = []
      var actions = ConversationActions(openSession: { opened.append($0) })
      actions.sessionTitle = { _ in "Review notes" }
      var values = NativeViewContext()
      values.conversationActions = actions
      environment.values = values
      let disclosures = TranscriptDisclosures()
      let cell = TranscriptSentMessageCell(
        style: .init(environment: environment), disclosures: disclosures)
      #if os(macOS)
        let screen = OffscreenWindow(NSView(), width: 220, height: 240)
        defer { screen.close() }
        cell.frame = screen.host.bounds
        screen.host.addSubview(cell)
      #endif
      cell.show(row, version: 0, width: 180)
      let closed = cell.idealHeight
      #expect(cell.subviews.count == 2)
      #expect(cell.header.recipient.frame.maxX <= cell.header.toggle.frame.minX)
      #if os(macOS)
        #expect(
          cell.header.recipient.accessibilityIdentifier() == "message-destination-open-target")
        #expect(cell.header.toggle.accessibilityValue() as? String == "First line")
        cell.header.recipient.performClick(nil)
        cell.header.toggle.performClick(nil)
      #else
        #expect(cell.header.recipient.accessibilityIdentifier == "message-destination-open-target")
        #expect(cell.header.toggle.accessibilityValue == "First line")
        cell.header.recipient.sendActions(for: .primaryActionTriggered)
        cell.header.toggle.sendActions(for: .primaryActionTriggered)
      #endif
      #expect(opened == ["target"])
      #expect(disclosures.madeChoice("outbound-send") == true)
      #expect(cell.subviews.count == 3 && cell.idealHeight > closed)
      let other = TranscriptSentMessageCell(style: cell.style, disclosures: disclosures)
      other.show(row, version: 0, width: 180)
      #expect(other.memberExpanded && other.idealHeight == cell.idealHeight)
    }

    @MainActor
    @Test("A delivery warning wraps in a split, retains its clock and reveals the transport error")
    func nativeDeliveryWarning() throws {
      let environment = TranscriptTableEnvironment()
      var opened: [String] = []
      var actions = ConversationActions(openSession: { opened.append($0) })
      actions.sessionTitle = { _ in "Review release notes" }
      var values = NativeViewContext()
      values.conversationActions = actions
      environment.values = values
      let disclosures = TranscriptDisclosures()
      let cell = TranscriptSentMessageCell(
        style: .init(environment: environment), disclosures: disclosures, grouped: true)
      #if os(macOS)
        let screen = OffscreenWindow(NSView(), width: 240, height: 240)
        defer { screen.close() }
        cell.frame = screen.host.bounds
        screen.host.addSubview(cell)
      #endif
      var uncertain = entry(receipt: #"{"error":"Connection closed"}"#)
      uncertain.call?.createdAt = Date(timeIntervalSince1970: 1_700_000_000)
      uncertain.result?.createdAt = uncertain.call?.createdAt?.addingTimeInterval(13)
      let row = nativeRow(uncertain)
      cell.show(row, version: 1, width: 640)
      let wideHeight = cell.idealHeight
      cell.show(row, version: 1, width: 144)
      #expect(cell.idealHeight > wideHeight)
      #expect(cell.header.toggle.frame.minY >= cell.header.recipient.frame.maxY)
      #expect(cell.header.toggle.frame.maxX <= 144 && cell.header.toggle.frame.width > 0)
      #if os(macOS)
        #expect(cell.header.duration?.stringValue == "13s")
        #expect(cell.header.toggle.accessibilityValue() as? String == "don't resend automatically")
        cell.header.recipient.performClick(nil)
        cell.header.toggle.performClick(nil)
        screen.settle()
        #expect(try screen.shows("Connection closed"))
      #else
        #expect(cell.header.duration?.text == "13s")
        #expect(cell.header.toggle.accessibilityValue == "don't resend automatically")
        cell.header.recipient.sendActions(for: .primaryActionTriggered)
        cell.header.toggle.sendActions(for: .primaryActionTriggered)
      #endif
      #expect(opened == ["target"])
      #expect(cell.memberExpanded && disclosures.madeChoice("outbound-send") == true)
    }

    @MainActor
    @Test("The full delivery warning fits its native label across narrow split widths")
    func nativeWarningFits() throws {
      let cell = TranscriptSentMessageCell(
        style: .init(environment: .init()), disclosures: .init(), grouped: true)
      var uncertain = entry(receipt: #"{"error":"Connection closed"}"#)
      uncertain.call?.createdAt = Date(timeIntervalSince1970: 1_700_000_000)
      uncertain.result?.createdAt = uncertain.call?.createdAt?.addingTimeInterval(13)
      let row = nativeRow(uncertain)
      cell.show(row, version: 0, width: 140)
      #if os(macOS)
        let note = try #require(
          cell.header.subviews.compactMap { $0 as? NSTextField }
            .first { $0.stringValue == "don't resend automatically" })
      #else
        let note = try #require(
          cell.header.subviews.compactMap { $0 as? UILabel }
            .first { $0.text == "don't resend automatically" })
      #endif
      for width in 100...250 {
        cell.show(row, version: 0, width: CGFloat(width))
        let available = CGSize(width: note.bounds.width, height: 1_000)
        #if os(macOS)
          let height = try #require(
            note.cell?.cellSize(forBounds: CGRect(origin: .zero, size: available)).height)
        #else
          let height = note.sizeThatFits(available).height
        #endif
        #expect(note.bounds.height >= ceil(height))
      }
    }

    @MainActor
    @Test(
      "The live delivery clock and refusal reason reset when the cell shows a different receipt")
    func nativeDeliveryClock() {
      let cell = TranscriptSentMessageCell(
        style: .init(environment: .init()), disclosures: .init(), grouped: true)
      var pending = entry()
      pending.isInLiveTurn = true
      pending.call?.createdAt = Date().addingTimeInterval(-15)
      cell.show(nativeRow(pending, live: true), version: 0, width: 144)
      #if os(macOS)
        #expect(cell.header.recipient.accessibilityLabel() == "Sending to another session")
      #else
        #expect(cell.header.recipient.accessibilityLabel == "Sending to another session")
      #endif
      #expect(cell.header.duration != nil)

      cell.show(
        nativeRow(entry(receipt: #"{"denied":true,"reason":"Delivery refused"}"#)), version: 2,
        width: 144)
      #if os(macOS)
        #expect(cell.header.toggle.accessibilityValue() as? String == "Delivery refused")
      #else
        #expect(cell.header.toggle.accessibilityValue == "Delivery refused")
      #endif
      cell.show(nativeRow(entry()), version: 3, width: 144)
      #expect(cell.header.duration == nil)
      cell.show(nativeRow(entry(receipt: #"{"queued":true}"#)), version: 4, width: 144)
      #expect(cell.header.duration == nil && !cell.memberExpanded)
    }

    @MainActor
    @Test("An already visible native recipient follows title and navigation availability")
    func nativeRecipientChanges() async {
      let environment = TranscriptTableEnvironment()
      let cell = TranscriptSentMessageCell(
        style: .init(environment: environment), disclosures: .init())
      cell.show(nativeRow(entry(receipt: #"{"queued":true}"#)), version: 0, width: 280)
      func changeTitle(_ title: String?, allowsOpen: Bool) async {
        var actions = ConversationActions()
        actions.sessionTitle = { _ in title }
        if allowsOpen { actions.openSession = { _ in } }
        var values = NativeViewContext()
        values.conversationActions = actions
        environment.values = values
        await withCheckedContinuation { ready in MainRunLoop.perform { ready.resume() } }
      }
      await changeTitle("", allowsOpen: true)
      #if os(macOS)
        #expect(cell.header.recipient.accessibilityLabel() == "To @Untitled session")
        #expect(cell.header.recipient.isEnabled)
      #else
        #expect(cell.header.recipient.accessibilityLabel == "To @Untitled session")
        #expect(cell.header.recipient.isUserInteractionEnabled)
      #endif
      await changeTitle("Renamed", allowsOpen: false)
      #if os(macOS)
        #expect(cell.header.recipient.accessibilityLabel() == "To @Renamed")
        #expect(!cell.header.recipient.isEnabled)
      #else
        #expect(cell.header.recipient.accessibilityLabel == "To @Renamed")
        #expect(!cell.header.recipient.isUserInteractionEnabled)
      #endif
    }

    @MainActor
    @Test(
      "A retained mixed tool group updates a native delivery warning in place when its receipt changes"
    )
    func nativeMixedGroup() throws {
      let accepted = entry(receipt: #"{"queued":true}"#)
      let original = ToolEntry(call: TranscriptFixture.toolCall("read"))
      let groups = TranscriptToolGroupChildren(
        style: .init(environment: .init()), disclosures: .init())
      func show(_ send: ToolEntry, version: Int) {
        groups.show(
          [original, send], group: .init(id: "tools", version: version, width: 220), width: 220)
      }
      show(accepted, version: 1)
      let send = try #require(groups.cards.last as? TranscriptSentMessageCell)
      #expect(groups.cards.first is TranscriptToolChildCard && send.subviews.count == 2)
      #if os(macOS)
        #expect(send.header.recipient.accessibilityLabel() == "To another session")
        #expect(!send.header.recipient.isEnabled)
      #else
        #expect(send.header.recipient.accessibilityLabel == "To another session")
        #expect(!send.header.recipient.isUserInteractionEnabled)
      #endif
      show(entry(receipt: #"{"delivery":"refused"}"#), version: 2)
      #expect(groups.cards.last === send)
      #if os(macOS)
        #expect(send.header.recipient.accessibilityLabel() == "Not sent to another session")
      #else
        #expect(send.header.recipient.accessibilityLabel == "Not sent to another session")
      #endif
      show(accepted, version: 3)
      #expect(groups.cards.count == 2 && groups.cards.last === send)
    }
  }
#endif
