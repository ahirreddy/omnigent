import Testing

@testable import OmnigentUIComponents

@Suite("Messages sent to other sessions")
struct OutboundSessionMessageTests {
  private func entry(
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
