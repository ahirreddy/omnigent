import Foundation
import Testing

@testable import OmnigentUIComponents

@Suite("Session mentions in typed question answers")
@MainActor
struct AnswerSessionMentionTests {
  @Test("A session marker stays in the custom answer that selected it")
  func questionTags() {
    let one = FormField(key: "one", title: "Reviewer", kind: .singleChoice, allowsCustom: true)
    let two = FormField(key: "two", title: "Owners", kind: .multipleChoice, allowsCustom: true)
    let row = AnswerSession(id: "conv_123", title: "Review [design] \"notes\"\n")
    let tag = AnswerSessionTag(session: row, existing: [])
    var draft = FormDraft()
    draft.custom = ["one": "Ask @Review design notes.", "two": "Ask @Review design notes."]
    draft.sessionTags["one"] = [tag]
    let values = draft.values(for: [one, two])
    guard case .text(let first) = values["one"] else {
      Issue.record("Missing answer")
      return
    }
    #expect(first.hasPrefix("Ask [Session: \"Review design notes\" id=conv_123 subagent=no].\n\n"))
    #expect(first.contains("sys_session_message"))
    #expect(values["two"] == .textList(values: ["Ask @Review design notes."]))
  }

  @Test("A mention follows the caret and stays open for a matching multiword title")
  func mentionQuery() {
    let source = "Ask @Design re today"
    let caret = source.index(source.startIndex, offsetBy: "Ask @Design re".count)
    let match = AnswerSessionField.mention(in: source, at: caret, titles: ["Design review"])
    #expect(match.map { String(source[$0]) } == "@Design re")
    #expect(AnswerSessionField.mention(in: source, at: caret, titles: ["Other"]) == nil)
    let email = "qa@example"
    #expect(AnswerSessionField.mention(in: email, at: email.endIndex, titles: []) == nil)
  }

  @Test("Colliding titles select their own IDs and a literal partial token stays text")
  func duplicateTitles() {
    let parent = AnswerSession(id: "conv_111", title: "Agent")
    let child = AnswerSession(id: "conv_222", title: "Agent", isSubagent: true)
    let first = AnswerSessionTag(session: parent, existing: [])
    let second = AnswerSessionTag(session: child, existing: [first])
    #expect(second.label == "Agent (conv_2)")
    let result = AnswerSessionTag.expand(
      "Ask @Agent, @Agent (conv_2), and @Agentish.", tags: [first, second])
    #expect(result.contains("\(parent.marker), \(child.marker), and @Agentish."))
    #expect(result.components(separatedBy: "[Tagged sessions:").count == 2)
    let bad = AnswerSessionTag(session: AnswerSession(id: "bad] value", title: "Bad"), existing: [])
    #expect(AnswerSessionTag.expand("@Bad", tags: [bad]) == "@Bad")
  }
}
