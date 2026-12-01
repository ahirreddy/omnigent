#if os(macOS)
  import Testing
  @testable import OmnigentUIComponents

  extension TranscriptTableModelTests {
    @Test(
      "Repeated assistive reads keep history in order and format only requested, changed labels")
    func accessibilityHistoryWork() {
      let messages = (0..<6_500).map { "message-\($0)" }
      let ids = [TranscriptTableRow.headerID] + messages + [TranscriptTableRow.footerID]
      var history = TranscriptAccessibleHistory<String>()
      var made = 0
      func proxy(_ id: String) -> String {
        made += 1
        return id
      }
      let mounted = [0: ["Load earlier"], 39: ["Question", "Copy"]]
      let children = history.children(ids: ids, mounted: mounted, makeProxy: proxy)
      #expect(made == messages.count && children.count == messages.count + 2)
      #expect(Array(children[38...41]) == ["message-37", "Question", "Copy", "message-39"])
      let last = history.children(ids: ids, mounted: [ids.count - 1: ["Retry"]], makeProxy: proxy)
      #expect(made == messages.count && last.first == messages.first && last.last == "Retry")
      let paged = [TranscriptTableRow.headerID, "older"] + ids.dropFirst()
      #expect(history.children(ids: paged, mounted: [:], makeProxy: proxy).first == "older")
      #expect(made == messages.count + 1)
      var reads = 0
      func text() -> String {
        reads += 1
        return "Answer \(reads)"
      }
      #expect(history.label(for: messages[0], version: 0, read: text) == "Answer 1")
      #expect(history.label(for: messages[0], version: 0, read: text) == "Answer 1")
      #expect(history.label(for: messages[0], version: 1, read: text) == "Answer 2")
      history.removed(messages[0])
      #expect(history.label(for: messages[0], version: 0, read: text) == "Answer 3")
    }
  }
#endif
