import Foundation
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
  import IOSurface
  import Observation
  import OmnigentViewTesting
  import Synchronization

  @testable import OmnigentUITestSupport
#elseif os(iOS)
  import UIKit
#endif

@Suite("Transcript launch defaults")
struct TranscriptLaunchDefaultsTests {
  @MainActor
  @Test("Chat defaults to TextKit and rasterized text runs")
  func launchDefaults() throws {
    #expect(NativeViewContext().markdownOutputRendering == .rich)
    let arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
    try #require(arguments[MessageTextSurface.key] == nil, "the run chose a text surface")
    #expect(MessageTextSurface(defaults: Self.defaults([:])) == .raster)
    #expect(
      MessageTextSurface(defaults: Self.defaults([MessageTextSurface.key: "textkit"]))
        == .textKit)
  }

  private static func defaults(_ values: [String: String]) -> UserDefaults {
    let suite = "message-text-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite) ?? .standard
    defaults.removePersistentDomain(forName: suite)
    for (key, value) in values { defaults.set(value, forKey: key) }
    return defaults
  }
}

#if os(macOS)
  @MainActor
  @Suite("A message's text as one TextKit document")
  struct MessageTextDocumentTests {
    @Test("Headings, emphasis, inline code and links keep their words and styles")
    func inlineStyles() throws {
      let document = MessageTextFixture.document(
        "# Title\n\nSome **bold**, *slanted*, `code` and [a link](https://example.com/a).")
      let text = document.text
      #expect(text.string == "Title\nSome bold, slanted, code and a link.")
      let ramp = MessageTextFixture.ramp
      let heading = try #require(MessageTextFixture.font(at: 0, in: text))
      #expect(heading.pointSize == ramp.heading(1))
      let bold = try #require(MessageTextFixture.font(at: "bold", in: text))
      #expect(abs(MessageTextFixture.weight(of: bold) - NSFont.Weight.bold.rawValue) < 0.01)
      let slanted = try #require(MessageTextFixture.font(at: "slanted", in: text))
      #expect(slanted.fontDescriptor.symbolicTraits.contains(.italic))
      let code = try #require(MessageTextFixture.font(at: "code", in: text))
      #expect(code.fontDescriptor.symbolicTraits.contains(.monoSpace))
      let link = MessageTextFixture.value(.link, at: "a link", in: text, as: URL.self)
      #expect(link == URL(string: "https://example.com/a"))
      #expect(document.links.map(\.url) == [URL(string: "https://example.com/a")])
    }

    @Test("List items hang their text past a marker; nested items and quotes indent further")
    func listsAndQuotes() throws {
      let document = MessageTextFixture.document(
        "- one\n- two\n  - nested\n\n3. three\n4. four\n\n> quoted")
      let text = document.text
      #expect(text.string == "\t•\tone\n\t•\ttwo\n\t•\tnested\n\t3.\tthree\n\t4.\tfour\nquoted")
      let two = try #require(
        MessageTextFixture.paragraph(at: MessageTextFixture.offset(of: "two", in: text), in: text))
      let nested = try #require(
        MessageTextFixture.paragraph(
          at: MessageTextFixture.offset(of: "nested", in: text), in: text))
      #expect(nested.headIndent > two.headIndent)
      let quoted = MessageTextFixture.offset(of: "quoted", in: text)
      let quotes = MessageTextFixture.value(
        .messageQuotes, at: quoted, in: text, as: MessageQuoteMarks.self)
      #expect(quotes?.bars.count == 1)
    }

    @Test("A code block is a header line and a paragraph per code line, colored, with Copy")
    func codeBlock() throws {
      let code = "let a = 1\n\nlet b = 2"
      let document = MessageTextFixture.document("Before\n\n```swift\n\(code)\n```")
      let text = document.text
      #expect(text.string == "Before\nSwift\nlet a = 1\n\nlet b = 2")
      #expect(document.hasWideBlocks)
      guard case .code(let copied, let language)? = document.chrome.values.first else {
        Issue.record("no code block control")
        return
      }
      #expect(copied == code && language == "swift")
      let first = MessageTextFixture.offset(of: "let a", in: text)
      let keyword = MessageTextFixture.value(
        .foregroundColor, at: first, in: text, as: NSColor.self)
      let plain = MessageTextFixture.value(
        .foregroundColor, at: first + 4, in: text, as: NSColor.self)
      #expect(keyword != nil && keyword != plain)
      let font = try #require(MessageTextFixture.font(at: first, in: text))
      #expect(font.fontDescriptor.symbolicTraits.contains(.monoSpace))
    }

    @Test("A table that fits is a row per line, cells on tab stops; a wide one stays a grid")
    func tables() throws {
      let markdown = "| Step | Owner | Latency |\n| --- | :---: | ---: |\n| 1 | `team-a` | 40 |"
      let document = MessageTextFixture.document(markdown)
      let text = document.text
      #expect(
        text.messageCopyText(in: NSRange(location: 0, length: text.length))
          == "Step\tOwner\tLatency\n1\tteam-a\t40")
      let row = try #require(
        MessageTextFixture.paragraph(
          at: MessageTextFixture.offset(of: "team-a", in: text), in: text))
      #expect(row.tabStops.map(\.alignment) == [.center, .right])
      let ramp = MessageTextFixture.ramp
      #expect(MessageTextSplit(MarkdownParser.parse(markdown), ramp: ramp).pieces.count == 1)
      let wide = "| Notes |\n| --- |\n| \(String(repeating: "wide words ", count: 60)) |"
      let pieces = MessageTextSplit(MarkdownParser.parse(wide), ramp: ramp).pieces
      guard pieces.count == 1, case .block(.table) = pieces[0].content else {
        Issue.record("a wide table should stay a grid: \(pieces.map(\.content))")
        return
      }
    }

    @Test("Display math, diagrams and nested rich blocks split a message into text runs and blocks")
    func splitAndNestedBlocks() {
      let markdown = """
        First paragraph.

        $$
        x^2
        $$

        Second paragraph.

        ```mermaid
        graph TD
          A --> B
        ```
        """
      let split = MessageTextSplit(MarkdownParser.parse(markdown), ramp: MessageTextFixture.ramp)
      let kinds = split.pieces.map { piece -> String in
        switch piece.content {
        case .text(let blocks): "text \(blocks.count)"
        case .block(.math): "math"
        case .block(.code(let language, _)): "code \(language ?? "")"
        case .block: "other"
        }
      }
      #expect(kinds == ["text 1", "math", "text 1", "code mermaid"])

      let nested = MarkdownParser.parse("Intro.\n\n- item\n\n  $$\n  x^2\n  $$\n\nOutro.")
      #expect(MessageTextSplit(nested, ramp: MessageTextFixture.ramp).pieces.count == 3)
    }

    @Test(
      "A copy gives plain text without markers, task boxes or placeholder lines",
      arguments: [
        ("- one\n- two\n  - nested\n\n3. three", "one\ntwo\nnested\nthree"),
        ("- [x] done\n- [ ] open", "done\nopen"),
        (
          "Before\n\n```swift\nlet a = 1\n\nlet b = 2\n```\n\nAfter",
          "Before\nlet a = 1\n\nlet b = 2\nAfter"
        ),
        ("Above\n\n---\n\nBelow", "Above\nBelow"),
        ("| A | B |\n| --- | --- |\n| 1 | 2 |", "A\tB\n1\t2"),
      ])
    func copiedText(markdown: String, copied: String) {
      let text = MessageTextFixture.document(markdown).text
      let whole = text.messageCopyText(in: NSRange(location: 0, length: text.length))
      #expect(whole.trimmingCharacters(in: .newlines) == copied, "\(text.string)")
    }

    @Test("Document cache shares equal documents, keeps returning rows, and rebuilds on Bold Text")
    func documentCacheAndBoldText() throws {
      let cache = MessageTextDocuments(limit: 2)
      func key(_ text: String, style: MessageTextStyle = MessageTextFixture.style)
        -> MessageTextDocumentKey
      {
        MessageTextDocumentKey(text: text, piece: 0, style: style, linked: [])
      }
      var built = 0
      let original = cache.document(for: key("Visible")) {
        built += 1
        return MessageTextFixture.document("Visible")
      }
      #expect(cache.document(for: key("Visible")) { MessageTextFixture.document("Visible") } === original)
      #expect(built == 1)
      _ = cache.prepare(for: key("Distant")) { MessageTextFixture.document("Distant") }
      _ = cache.prepare(for: key("Visible"), forDisplay: true) { original }
      _ = cache.prepare(for: key("New")) { MessageTextFixture.document("New") }
      #expect(cache.cached(key("Visible")) === original && cache.cached(key("Distant")) == nil)

      var env = NativeViewContext()
      env.legibilityWeight = .bold
      let bold = MessageTextStyle(environment: env, code: MessageCodeFont())
      #expect(!MessageTextFixture.style.hasSameLook(as: bold))
      let blocks = MarkdownParser.parse("Plain **strong** `inline`.")
      let regularDoc = MessageTextFixture.document("Plain **strong** `inline`.")
      var boldBuilder = MessageTextBuilder(palette: MessageTextPalette(bold))
      let boldDoc = boldBuilder.document(blocks)
      let old = try #require(MessageTextFixture.font(at: "Plain", in: regularDoc.text))
      let new = try #require(MessageTextFixture.font(at: "Plain", in: boldDoc.text))
      #expect(MessageTextFixture.weight(of: new) > MessageTextFixture.weight(of: old))
    }

    @Test("A paragraph's typeset math is an image on its baseline; headings and cells keep text")
    func inlineMath() throws {
      let markdown = "Area \\(x^2\\) here.\n\n## Heading \\(x^2\\)\n\n| A |\n| --- |\n| \\(x^2\\) |"
      let blocks = MarkdownParser.parse(markdown)
      #expect(MarkdownBlock.inlineMath(in: blocks) == ["x^2"], "a paragraph's math only")
      let context = try #require(
        unsafe CGContext(
          data: nil, width: 40, height: 36, bitsPerComponent: 8, bytesPerRow: 0,
          space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      let image = try #require(context.makeImage())
      let typeset = RenderedRichBlock(
        image: image, scale: 2, size: CGSize(width: 20, height: 18), baseline: 14)
      var builder = MessageTextBuilder(palette: MessageTextPalette(MessageTextFixture.style))
      builder.typesetMath = ["x^2": typeset]
      let text = builder.document(blocks).text
      let spot = MessageTextFixture.offset(of: "\u{FFFC}", in: text)
      #expect(spot == 5)
      let math = try #require(
        MessageTextFixture.value(.messageMath, at: spot, in: text, as: MessageMathMark.self))
      #expect(math.baseline == 14 && math.size == CGSize(width: 20, height: 18))
      let whole = NSRange(location: 0, length: text.length)
      #expect(text.messageCopyText(in: whole).hasPrefix("Area x² here.\n"))
    }
  }

  @MainActor
  @Suite("A TextKit message's code block controls", .serialized)
  struct MessageTextCodeBlockTests {
    private static let longCode =
      "```swift\nlet a = \"\(String(repeating: "longIdentifier ", count: 30))\"\nlet b = 2\n```"

    private final class ScrollSpy: NSResponder {
      var scrolls = 0
      override func scrollWheel(with event: NSEvent) { scrolls += 1 }
    }

    private static func scroll(across: Int32, down: Int32) throws -> NSEvent {
      let event = CGEvent(
        scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: down,
        wheel2: across, wheel3: 0)
      return try #require(event.flatMap(NSEvent.init(cgEvent:)))
    }

    @Test(
      "Wrap off scrolls a code block's long lines sideways over its hidden text; on wraps again")
    func codeWrap() throws {
      let screen = transcriptScreen(
        { MessageMarkdown(text: Self.longCode).makeView(in: $0) }, width: 500, height: 600)
      defer { screen.close() }
      let content = try #require(MessageTextFixture.contentViews(in: screen).first)
      let header = try #require(content.subviews.compactMap { $0 as? MessageCodeHeaderView }.first)
      let wrapped = content.frame.height
      #expect(header.wrapsLines && content.overflows.isEmpty)
      try screen.click(header.wrapButton)
      screen.settle()
      #expect(!header.wrapsLines)
      let overflow = try #require(content.overflows.values.first)
      #expect(overflow.contentWidth > overflow.bounds.width)
      #expect(overflow.textView.string.contains("let b = 2"))
      let transcript = ScrollSpy()
      let next = unsafe overflow.nextResponder
      unsafe overflow.nextResponder = transcript
      defer { unsafe overflow.nextResponder = next }
      overflow.scrollWheel(with: try Self.scroll(across: 0, down: -40))
      #expect(transcript.scrolls == 1, "a vertical scroll goes on to the transcript")
      overflow.scrollWheel(with: try Self.scroll(across: -60, down: 0))
      #expect(transcript.scrolls == 1, "a sideways one stays with the code")
      try screen.click(header.wrapButton)
      screen.settle()
      #expect(header.wrapsLines && content.overflows.isEmpty)
      #expect(abs(content.frame.height - wrapped) < 1)
    }
  }

  @MainActor
  @Observable
  private final class StreamedAnswer {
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

  @MainActor
  @Suite("A streaming TextKit message and view pool", .serialized)
  struct MessageTextStreamingAndViewTests {
    private func color(of word: String, in view: MessageTextContentView) throws -> NSColor? {
      let text = try #require(view.textView.textContentStorage?.attributedString)
      return MessageTextFixture.value(.foregroundColor, at: word, in: text, as: NSColor.self)
    }

    @Test("Each update lands in the same text view, which grows; settling highlights and keeps it")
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
      #expect(MessageTextFixture.contentViews(in: screen).first === view)
      #expect(view.frame.height > height)
      answer.text += "\n\n```swift\nlet a = 1"
      await screen.settleTasks()
      #expect(try color(of: "let", in: view) == color(of: "a = 1", in: view))
      answer.text += "\n```"
      answer.isStreaming = false
      await screen.settleTasks()
      #expect(MessageTextFixture.contentViews(in: screen).first === view && !view.isStreaming)
      #expect(try color(of: "let", in: view) != color(of: "a = 1", in: view))
      #expect(view.subviews.contains { $0 is MessageCodeHeaderView })
    }

    @Test("Streaming a paragraph remeasures its open tail and preserves closed prefix bounds")
    func streamRefitsOpenTailAndPrefixBounds() {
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
      }
      check(240, against: first, from: 0)
      let wrap = document(history + String(repeating: "Open line ", count: 30))
      view.show(wrap, isStreaming: true)
      check(240, against: wrap, from: first.tailStart)
      check(480, against: wrap, from: 0)
      let edited = document("A replacement with emoji 🙂\n\nNew tail")
      view.show(edited, isStreaming: true, continuesStream: false)
      check(480, against: edited, from: 0)

      let origin = MessageTextClosedPrefix.Origin()
      let old = NSAttributedString(string: "🙂\nOne")
      let next = NSAttributedString(string: "🙂\nOne grows")
      let kept = MessageTextClosedPrefix(length: 3, origin: origin).unchangedLength(
        from: old, to: next, with: .init(length: 6, origin: origin), upTo: 8)
      #expect(kept == 3)

      let original = NSMutableAttributedString(string: "One\nOpen this\nTail")
      let target = NSRange(location: 9, length: 4)
      let link = NSAttributedString.Key("link-target")
      original.addAttribute(link, value: "https://example.org/old", range: target)
      let updated = NSMutableAttributedString(attributedString: original)
      updated.addAttribute(link, value: "https://example.org/new", range: target)
      let prefix = MessageTextClosedPrefix(length: 14, origin: nil)
      #expect(prefix.unchangedLength(from: original, to: updated, with: prefix, upTo: .max) == 4)
      #expect(prefix.unchangedLength(from: original, to: original, with: prefix, upTo: .max) == 14)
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
      #expect(intro.layoutPasses == passes)
    }

    @Test("Views reuse across rows and drop idle entries when the look changes")
    func viewPoolAndStaleLooks() throws {
      let long = String(repeating: "Words that wrap across the column. ", count: 12)
      let document = MessageTextFixture.document(long)
      let first = MessageTextHostView()
      first.show(document, fillsWidth: true) { _ in }
      let made = MessageTextViews.shared.made
      let content = try #require(first.content)
      _ = first.fittingSize(for: 500)
      first.releaseContent()
      let second = MessageTextHostView()
      second.show(document, fillsWidth: true) { _ in }
      #expect(second.content === content && MessageTextViews.shared.made == made)
      _ = second.fittingSize(for: 500)
      #expect(content.layoutPasses == 1)
      second.releaseContent()

      let light = MessageTextFixture.style
      var darkEnv = NativeViewContext()
      darkEnv.colorScheme = .dark
      let dark = MessageTextStyle(environment: darkEnv, code: MessageCodeFont())
      func doc(_ style: MessageTextStyle) -> MessageTextDocument {
        var builder = MessageTextBuilder(palette: MessageTextPalette(style))
        return builder.document(MarkdownParser.parse("Words"))
      }
      let views = MessageTextViews(limit: 8)
      views.checkIn(views.checkOut(doc(light)))
      #expect(views.idleCount == 1)
      _ = views.checkOut(doc(dark))
      #expect(views.idleCount == 0)
    }

    @Test("A link opens through the app on a click and shows the hand under the pointer")
    func links() throws {
      let address = "https://example.com/first"
      let hosted = LinkedTextScreen({ values in
        let message = MessageMarkdown(
          text: "Plain words, then [the site](\(address)), then more plain words.")
        return NativeStack(insets: .init(40), views: [message.makeView(in: values)])
      })
      defer { hosted.screen.close() }
      let content = try #require(MessageTextFixture.contentViews(in: hosted.screen).first)
      let link = try #require(content.linkRects.first)
      let text = content.textView
      #expect(link.url.absoluteString == address && text.isSelectable && !text.isEditable)
      let center = text.convert(
        CGPoint(x: link.rect.midX, y: link.rect.midY), to: hosted.screen.host)
      #expect(try hosted.openedByClicking(center) == [address])
      let beside = text.convert(
        CGPoint(x: link.rect.minX - 30, y: link.rect.midY), to: hosted.screen.host)
      #expect(try hosted.openedByClicking(beside).isEmpty)
      NSCursor.arrow.set()
      text.mouseMoved(with: try hosted.moved(to: center))
      #expect(NSCursor.current == NSCursor.pointingHand)
    }
  }

  nonisolated private final class PrewarmTally: Sendable {
    private struct Counts {
      var running = 0
      var most = 0
      var done: [String] = []
    }
    private let counts = Mutex(Counts())
    var most: Int { counts.withLock { $0.most } }
    var done: [String] { counts.withLock { $0.done } }
    func run(_ text: String) {
      counts.withLock {
        $0.running += 1
        $0.most = max($0.most, $0.running)
      }
      Thread.sleep(forTimeInterval: 0.05)
      counts.withLock {
        $0.running -= 1
        $0.done.append(text)
      }
    }
  }

  @MainActor
  @Suite("TextKit prewarm and raster runs", .serialized)
  struct MessageTextPrewarmAndRasterTests {
    private static let answer = """
      ## Step 3

      A paragraph with `code` and [a link](https://example.com/a).

      ```swift
      let a = 1
      let b = 2
      ```
      """

    private var style: MessageTextRasterStyle {
      let palette = MessageTextPalette(MessageTextFixture.style)
      return MessageTextRasterStyle(
        codeSurface: palette.codeSurface.cgColor, codeHeader: palette.hover.cgColor,
        separator: palette.separator.cgColor, border: palette.border.cgColor,
        quoteBar: palette.tertiary.cgColor, link: palette.link.cgColor, codeRadius: 16)
    }

    private func raster(_ document: MessageTextDocument, width: CGFloat, scale: CGFloat)
      -> MessageTextRaster
    {
      MessageTextRaster.make(document.run, width: width, scale: scale, style: style)
    }

    @Test("An answer offered before the width is known lays out once a row shows the width")
    func laysOutAhead() async throws {
      let prewarm = MessageTextPrewarm(limit: 8)
      prewarm.offer(Self.answer)
      let palette = MessageTextPalette(MessageTextFixture.style)
      prewarm.note(palette: palette, width: 500)
      let key = MessageTextDocumentKey(
        text: Self.answer, piece: 0, style: MessageTextFixture.style, linked: [])
      var document: MessageTextDocument?
      for _ in 0..<400 {
        if let found = prewarm.takeDocument(for: key) {
          document = found
          break
        }
        try await Task.sleep(for: .milliseconds(10))
      }
      let ready = try #require(document)
      let built = MessageTextFixture.document(Self.answer)
      #expect(ready.text.string == built.text.string)
      let view = MessageTextContentView(document: ready)
      #expect(ready.takePreparedLayout() == nil)
      let size = view.fittingSize(for: 500, fillsWidth: true)
      let fresh = MessageTextContentView(document: built).fittingSize(for: 500, fillsWidth: true)
      #expect(size == fresh)
    }

    @Test("Prewarm workers run concurrently, deduplicate work, and redraw after resize")
    func prewarmWorkersAndResize() async throws {
      let tally = PrewarmTally()
      let queue = MessageTextPrewarmQueue<Int>(limit: 8, workers: 3) { text, _, _ in
        tally.run(text)
      }
      queue.setContext(1) { _ in false }
      queue.prioritize(["a", "b", "c", "d"], at: [0, 1, 2, 3])
      for _ in 0..<200 where tally.done.count < 4 {
        try await Task.sleep(for: .milliseconds(10))
      }
      #expect(tally.done.count == 4 && tally.most > 1)
      queue.prioritize(["a"], at: [0])
      queue.offer("b")
      #expect(queue.pendingTexts.isEmpty)
    }

    @Test("Only cited glyphs offer Copy Path, including before a file is verified")
    func copyFileCitation() throws {
      let document = MessageTextFixture.document(
        "🌿 [Notes](docs/missing.md:7) and [Web](https://example.com).")
      let drawn = raster(document, width: 410, scale: 2)
      let area = try #require(drawn.fileAreas.first)
      #expect(area.path == "docs/missing.md:7")
      let view = MessageTextContentView(document: document)
      var copied = [String]()
      view.copyFileCitation = { copied.append($0) }
      _ = view.measurement(for: 410)
      let point = CGPoint(x: area.rect.midX, y: area.rect.midY)
      let item = try #require(view.textView.fileMenu?(point)?.items.first)
      #expect(item.title == "Copy Path" && view.link(at: point) == nil)
      let action = try #require(item.action)
      #expect(NSApplication.shared.sendAction(action, to: item.target, from: item))
      #expect(copied == ["docs/missing.md:7"])
      let link = try #require(drawn.links.first)
      #expect(view.fileMenu(at: CGPoint(x: link.rect.midX, y: link.rect.midY)) == nil)
    }

    @Test("Raster cache enforces byte budget and raster view swaps bitmap and live overlay cleanly")
    func rasterBudgetAndOverlay() throws {
      let document = MessageTextFixture.document(Self.answer)
      let drawn = raster(document, width: 500, scale: 2)
      let liveMeasure = MessageTextContentView(document: document).measurement(for: 500)
      #expect(
        drawn.size == MessageTextSize(height: liveMeasure.height, usedWidth: liveMeasure.usedWidth))

      let one = raster(MessageTextFixture.document("One line."), width: 300, scale: 1)
      let rasters = MessageTextRasters(byteLimit: one.byteCount * 2)
      let keys = (0..<3).map { MessageTextRasterKey(document: UInt64($0), width: 300, scale: 1) }
      rasters.store(one, for: keys[0])
      rasters.store(raster(MessageTextFixture.document("Two."), width: 300, scale: 1), for: keys[1])
      _ = rasters.raster(for: keys[0])
      rasters.store(
        raster(MessageTextFixture.document("Three."), width: 300, scale: 1), for: keys[2])
      #expect(rasters.contains(keys[0]) && !rasters.contains(keys[1]) && rasters.contains(keys[2]))

      let view = MessageTextRasterView(document: document, raster: drawn)
      view.frame = CGRect(x: 0, y: 0, width: 500, height: drawn.size.height)
      view.layoutSubtreeIfNeeded()
      view.releaseBitmap()
      #expect(view.isReleased && view.raster.surface == nil && view.raster.links == drawn.links)
      view.show(drawn)
      #expect(!view.isReleased && view.raster === drawn)
      let live = view.activate()
      #expect(view.live === live && live.frame == view.bounds)
      view.deactivate()
      #expect(view.live == nil)
    }
  }
#elseif os(iOS)
  @MainActor
  @Suite("A live UIKit Markdown run")
  struct MobileMessageRunTests {
    @Test("A streaming update keeps the selection in a completed paragraph")
    func selectedPrefix() throws {
      func block(_ tail: String) -> MessageTextBlocksView {
        MessageTextBlocksView(
          source: nil, blocks: MarkdownParser.parse("Select this.\n\n" + tail), linked: [],
          code: MessageCodeFont(), fillsWidth: true, isStreaming: true, lastBlockIsOpen: true)
      }
      let view = block("Next").makeView(in: .init())
      let initial = view.contentSizeThatFits(width: 180)
      let text = try #require(
        view.control.subviews.compactMap { $0 as? MessageTextSelectionView }.first)
      text.selectedRange = NSRange(location: 0, length: 6)
      view.apply(block(String(repeating: "More words ", count: 20)), in: .init())
      #expect(view.contentSizeThatFits(width: 180).height > initial.height)
      #expect(text.copiedText == "Select")
      view.control.releaseContent()
      #expect(text.text.isEmpty && view.control.fittingSize(for: 180) == nil)
    }
  }
#endif
