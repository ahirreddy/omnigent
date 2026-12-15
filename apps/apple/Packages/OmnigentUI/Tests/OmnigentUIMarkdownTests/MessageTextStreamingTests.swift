#if os(macOS)
  import AppKit
  import Observation
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// An answer as it streams in.
  @MainActor
  @Observable
  final class StreamedAnswer {
    var text: String
    var isStreaming = true

    init(_ text: String) {
      self.text = text
    }
  }

  private final class StreamedAnswerHost: NativeSlot {
    private let observation = NativeObservation()
    init(answer: StreamedAnswer) {
      super.init(frame: .zero)
      observation.start {
        MarkdownView(answer.text, isStreaming: answer.isStreaming)
      } deliver: { [weak self] input in
        if let view = self?.content {
          input.update(view, in: .init())
        } else {
          self?.content = input.makeView(in: .init())
        }
      }
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
  }

  /// A streaming answer in the TextKit renderer: its text view takes each update in place.
  @MainActor
  @Suite("A streaming TextKit message", .serialized)
  struct MessageTextStreamingTests {
    private func color(of word: String, in view: MessageTextContentView) throws -> NSColor? {
      let text = try #require(view.textView.textContentStorage?.attributedString)
      return MessageTextFixture.value(.foregroundColor, at: word, in: text, as: NSColor.self)
    }

    @Test("Each update lands in the same text view, which grows; settling keeps it")
    func streams() async throws {
      let answer = StreamedAnswer("First paragraph")
      let screen = transcriptScreen(StreamedAnswerHost(answer: answer), width: 520, height: 700)
      defer { screen.close() }
      let view = try #require(MessageTextFixture.contentViews(in: screen).first)
      #expect(view.isStreaming && view.textView.string == "First paragraph")
      let height = view.frame.height
      answer.text =
        "First paragraph.\n\nA second one, long enough to wrap: "
        + String(repeating: "more words ", count: 20)
      await screen.settleTasks()
      #expect(MessageTextFixture.contentViews(in: screen).first === view, "the same view")
      #expect(view.textView.string.hasPrefix("First paragraph.\nA second one"))
      #expect(view.frame.height > height, "the row grew: \(view.frame.height) from \(height)")
      answer.text += "\n\n```swift\nlet a = 1"
      await screen.settleTasks()
      #expect(try color(of: "let", in: view) == color(of: "a = 1", in: view), "still open")
      answer.text += "\n```"
      answer.isStreaming = false
      await screen.settleTasks()
      #expect(MessageTextFixture.contentViews(in: screen).first === view, "settling keeps it")
      #expect(!view.isStreaming)
      #expect(try color(of: "let", in: view) != color(of: "a = 1", in: view), "colored once closed")
      #expect(view.subviews.contains { $0 is MessageCodeHeaderView })
    }

    @Test("An update keeps the text before the old last block, or before a paragraph that changed")
    func unchangedPrefix() {
      func document(_ markdown: String) -> MessageTextDocument {
        var builder = MessageTextBuilder(palette: MessageTextPalette(MessageTextFixture.style))
        builder.lastBlockIsOpen = true
        return builder.document(MarkdownParser.parse(markdown))
      }
      let old = document("Intro.\n\nSecond")
      #expect(old.tailStart == 7, "after \"Intro.\\n\"")
      let length = old.text.length
      let grown = document("Intro.\n\nSecond line")
      #expect(MessageTextDocument.unchangedPrefix(of: old, and: grown, upTo: length) == 7)
      let changed = document("Other.\n\nSecond line")
      #expect(MessageTextDocument.unchangedPrefix(of: old, and: changed, upTo: length) == 0)
      let shorter = document("Intro.")
      #expect(MessageTextDocument.unchangedPrefix(of: old, and: shorter, upTo: length) <= 6)
    }

    @Test("Streaming a paragraph remeasures its open tail and preserves the closed block geometry")
    func streamRefitsOpenTail() {
      let builder = MessageTextStreamBuilder(palette: MessageTextPalette(MessageTextFixture.style))
      let history = "# Heading\n\n> Quoted text\n\n```sh\necho example\n```\n\n"
      func document(_ source: String) -> MessageTextDocument {
        builder.document(MarkdownParser.parse(source))
      }
      let first = document(history + "Open")
      let view = MessageTextContentView(document: first, isStreaming: true)
      func check(_ width: CGFloat, against next: MessageTextDocument, from start: Int) {
        let reference = MessageTextContentView(document: next)
        #expect(view.measurement(for: width) == reference.measurement(for: width))
        #expect(view.fragmentFit.measuredFrom == start)
        #expect(view.chromeViews.mapValues(\.frame) == reference.chromeViews.mapValues(\.frame))
        func shapes(_ view: MessageTextContentView) -> [MessageTextShape] {
          view.subviews.compactMap { $0 as? MessageTextLayersView }.first?.shapes ?? []
        }
        #expect(shapes(view) == shapes(reference))
      }
      check(240, against: first, from: 0)
      let wrap = document(history + String(repeating: "Open line ", count: 30))
      view.show(wrap, isStreaming: true)
      check(240, against: wrap, from: first.tailStart)
      check(480, against: wrap, from: 0)
      let next = document(history + "Changed tail\n\nA new paragraph")
      view.show(next, isStreaming: true)
      check(480, against: next, from: wrap.tailStart)
      let edited = document("A replacement with emoji 🙂\n\nNew tail")
      view.show(edited, isStreaming: true, continuesStream: false)
      check(480, against: edited, from: 0)
      view.show(next, isStreaming: false)
      check(480, against: next, from: 0)
    }

    @Test("The retained UTF-16 prefix fits both closed regions and the actual text storage")
    func closedPrefixBounds() {
      let origin = MessageTextClosedPrefix.Origin()
      let old = NSAttributedString(string: "🙂\nOne")
      let next = NSAttributedString(string: "🙂\nOne grows")
      func retained(_ first: Int, _ second: Int, _ storage: Int) -> Int {
        MessageTextClosedPrefix(length: first, origin: origin).unchangedLength(
          from: old, to: next, with: .init(length: second, origin: origin), upTo: storage)
      }
      #expect(retained(3, 6, 8) == 3)
      #expect(retained(6, 3, 8) == 3)
      #expect(retained(6, 6, 2) == 2)
      #expect(retained(.max, .max, .max) == old.length)
      #expect(retained(6, 6, -1) == 0)
      #expect(retained(6, 0, 8) == 0)
      let larger = MessageTextClosedPrefix(length: next.length, origin: origin)
      #expect(larger.unchangedLength(from: next, to: old, with: larger, upTo: .max) == old.length)
    }

    @Test(
      "Independently formatted links with the same visible text retain only unchanged paragraphs")
    func independentPrefixAttributes() {
      let original = NSMutableAttributedString(string: "One\nOpen this\nTail")
      let target = NSRange(location: 9, length: 4)
      let link = NSAttributedString.Key("link-target")
      original.addAttribute(link, value: "https://example.org/old", range: target)
      let updated = NSMutableAttributedString(attributedString: original)
      updated.addAttribute(link, value: "https://example.org/new", range: target)
      let prefix = MessageTextClosedPrefix(length: 14, origin: nil)
      #expect(prefix.unchangedLength(from: original, to: updated, with: prefix, upTo: .max) == 4)
      #expect(prefix.unchangedLength(from: original, to: original, with: prefix, upTo: .max) == 14)
      let first = MessageTextClosedPrefix(length: 14, origin: .init())
      let second = MessageTextClosedPrefix(length: 14, origin: .init())
      #expect(first.unchangedLength(from: original, to: updated, with: second, upTo: .max) == 4)
      #expect(first.unchangedLength(from: original, to: original, with: second, upTo: .max) == 14)
      updated.addAttribute(.init("emphasis"), value: 1, range: NSRange(location: 0, length: 1))
      #expect(prefix.unchangedLength(from: original, to: updated, with: prefix, upTo: .max) == 0)
    }

    @Test("A run before the streaming block keeps its layout while the answer streams on")
    func earlierRunsKeepTheirLayout() async throws {
      let answer = StreamedAnswer("Intro.\n\n$$\nx^2\n$$\n\nAfter")
      let screen = transcriptScreen(StreamedAnswerHost(answer: answer), width: 520, height: 700)
      defer { screen.close() }
      let views = MessageTextFixture.contentViews(in: screen)
      #expect(views.map(\.textView.string) == ["Intro.", "After"])
      let intro = try #require(views.first)
      let passes = intro.layoutPasses
      answer.text += " and more"
      await screen.settleTasks()
      #expect(MessageTextFixture.contentViews(in: screen).last?.textView.string == "After and more")
      #expect(intro.layoutPasses == passes, "an unchanged run lays out nothing again")
    }
  }
#endif
