import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

#if os(macOS)
  import AppKit
  import IOSurface
  import Observation
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Synchronization
  import WebKit
#elseif os(iOS)
  import UIKit
#endif

#if os(macOS)
  @MainActor final class LinkedTextScreen {
    let screen: OffscreenWindow<NSView>
    private let (slot, log) = (ViewSlot(NSView()), HostLog())
    var opened: [String] { log.entries }
    init(_ makeView: @MainActor (NativeViewContext) -> NSView, width: CGFloat = 700) {
      screen = OffscreenWindow(slot, width: width, height: 500)
      show(makeView)
    }
    func show(_ makeView: @MainActor (NativeViewContext) -> NSView) {
      var ctx = NativeViewContext(view: screen.host)
      (ctx.flattensGlass, ctx.openURL) = (true, { [log] in log.add($0.absoluteString) })
      slot.show(makeView(ctx), on: screen)
      screen.window.makeKey()
      NSCursor.arrow.set()
    }
    var linkRects: [CGRect] {
      MessageTextFixture.contentViews(in: screen).flatMap { content in
        content.linkRects.map { content.textView.convert($0.rect, to: screen.host) }
      }
    }
    func openedByClicking(_ point: CGPoint) throws -> [String] {
      log.clear()
      screen.window.makeFirstResponder(nil)
      try screen.click(point)
      screen.settle()
      return opened
    }
    func moved(to point: CGPoint) throws -> NSEvent {
      try screen.mouseEvent(
        .mouseMoved, location: screen.host.convert(point, to: nil), count: 0, pressure: 0)
    }
  }

  extension OffscreenWindow {
    func dragSelection(from start: CGPoint, to end: CGPoint) throws {
      func evt(_ type: NSEvent.EventType, _ pt: CGPoint, _ delay: TimeInterval) throws -> NSEvent {
        try mouseEvent(type, location: host.convert(pt, to: nil), delay: delay)
      }
      let mid = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
      nonisolated(unsafe) let rest = [
        try evt(.leftMouseDragged, mid, 0.03), try evt(.leftMouseDragged, end, 0.04),
        try evt(.leftMouseUp, end, 0.05),
      ]
      let post = Timer(timeInterval: 0.03, repeats: false) { _ in
        MainActor.assumeIsolated {
          for item in unsafe rest { NSApp.postEvent(item, atStart: false) }
        }
      }
      RunLoop.main.add(post, forMode: .common)
      window.makeKey()
      send(try evt(.leftMouseDown, start, 0))
      post.invalidate()
      NSApp.discardEvents(matching: [.leftMouseDragged, .leftMouseUp], before: nil)
      settle()
    }
  }

  @MainActor @Suite("TextKit documents, streaming, prewarm & raster", .serialized)
  struct MessageTextDocumentAndRuntimeTests {
    private typealias Fix = MessageTextFixture
    private static let sampleAnswer =
      "## Step 3\n\nA paragraph with `code` and [a link](https://example.com/a).\n\n```swift\nlet a = 1\nlet b = 2\n```"
    private var rasterStyle: MessageTextRasterStyle {
      let pal = MessageTextPalette(Fix.style)
      return MessageTextRasterStyle(
        codeSurface: pal.codeSurface.cgColor, codeHeader: pal.hover.cgColor,
        separator: pal.separator.cgColor, border: pal.border.cgColor,
        quoteBar: pal.tertiary.cgColor, link: pal.link.cgColor, codeRadius: 16)
    }

    @Test func documentFormattingListsCodeAndTables() throws {
      let doc = Fix.document(
        "# Title\n\nSome **bold**, *slanted*, `code` and [a link](https://example.com/a).")
      let text = doc.text
      let hFont = try #require(Fix.font(at: 0, in: text))
      let bFont = try #require(Fix.font(at: "bold", in: text))
      let sFont = try #require(Fix.font(at: "slanted", in: text))
      let cFont = try #require(Fix.font(at: "code", in: text))
      let listDoc = Fix.document("- one\n- two\n  - nested\n\n3. three\n4. four\n\n> quoted").text
      let two = try #require(Fix.paragraph(at: Fix.offset(of: "two", in: listDoc), in: listDoc))
      let nested = try #require(
        Fix.paragraph(at: Fix.offset(of: "nested", in: listDoc), in: listDoc))
      let codeDoc = Fix.document("Before\n\n```swift\nlet a = 1\n\nlet b = 2\n```")
      guard case .code(let copiedCode, let language)? = codeDoc.chrome.values.first else {
        Issue.record("missing code chrome")
        return
      }
      let firstOff = Fix.offset(of: "let a", in: codeDoc.text)
      let kwColor = Fix.value(.foregroundColor, at: firstOff, in: codeDoc.text, as: NSColor.self)
      let rhsColor = Fix.value(
        .foregroundColor, at: firstOff + 4, in: codeDoc.text, as: NSColor.self)
      let codeFont = try #require(Fix.font(at: firstOff, in: codeDoc.text))
      let tblMd = "| Step | Owner | Latency |\n| --- | :---: | ---: |\n| 1 | `team-a` | 40 |"
      let tblDoc = Fix.document(tblMd).text
      let widePieces = MessageTextSplit(
        MarkdownParser.parse(
          "| Notes |\n| --- |\n| \(String(repeating: "wide words ", count: 60)) |"), ramp: Fix.ramp
      ).pieces
      #expect(
        text.string == "Title\nSome bold, slanted, code and a link."
          && hFont.pointSize == Fix.ramp.heading(1)
          && abs(Fix.weight(of: bFont) - NSFont.Weight.bold.rawValue) < 0.01
          && sFont.fontDescriptor.symbolicTraits.contains(.italic)
          && cFont.fontDescriptor.symbolicTraits.contains(.monoSpace)
          && Fix.value(.link, at: "a link", in: text, as: URL.self)
            == URL(string: "https://example.com/a")
          && doc.links.map(\.url) == [URL(string: "https://example.com/a")]
          && listDoc.string == "\t•\tone\n\t•\ttwo\n\t•\tnested\n\t3.\tthree\n\t4.\tfour\nquoted"
          && nested.headIndent > two.headIndent
          && Fix.value(
            .messageQuotes, at: Fix.offset(of: "quoted", in: listDoc), in: listDoc,
            as: MessageQuoteMarks.self)?.bars.count == 1
          && codeDoc.text.string == "Before\nSwift\nlet a = 1\n\nlet b = 2" && codeDoc.hasWideBlocks
          && copiedCode == "let a = 1\n\nlet b = 2" && language == "swift"
          && kwColor != nil && kwColor != rhsColor
          && codeFont.fontDescriptor.symbolicTraits.contains(.monoSpace)
          && tblDoc.messageCopyText(in: NSRange(location: 0, length: tblDoc.length))
            == "Step\tOwner\tLatency\n1\tteam-a\t40"
          && Fix.paragraph(at: Fix.offset(of: "team-a", in: tblDoc), in: tblDoc)?.tabStops.map(
            \.alignment) == [.center, .right]
          && MessageTextSplit(MarkdownParser.parse(tblMd), ramp: Fix.ramp).pieces.count == 1
          && widePieces.count == 1)
      if case .block(.table) = widePieces[0].content {} else { Issue.record("wide table not grid") }
    }

    @Test func splitCopyTextCacheBoldAndInlineMath() throws {
      let splitMd = "First.\n\n$$\nx^2\n$$\n\nSecond.\n\n```mermaid\ngraph TD\n  A --> B\n```"
      let kinds = MessageTextSplit(MarkdownParser.parse(splitMd), ramp: Fix.ramp).pieces.map {
        switch $0.content {
        case .text(let blocks): "text \(blocks.count)"
        case .block(.math): "math"
        case .block(.code(let lang, _)): "code \(lang ?? "")"
        case .block: "other"
        }
      }
      for (markdown, expected) in [
        ("- one\n- two\n  - nested\n\n3. three", "one\ntwo\nnested\nthree"),
        ("- [x] done\n- [ ] open", "done\nopen"),
        (
          "Before\n\n```swift\nlet a = 1\n\nlet b = 2\n```\n\nAfter",
          "Before\nlet a = 1\n\nlet b = 2\nAfter"
        ), ("Above\n\n---\n\nBelow", "Above\nBelow"),
        ("| A | B |\n| --- | --- |\n| 1 | 2 |", "A\tB\n1\t2"),
      ] {
        let attr = Fix.document(markdown).text
        #expect(
          attr.messageCopyText(in: NSRange(location: 0, length: attr.length))
            .trimmingCharacters(in: .newlines) == expected)
      }
      let cache = MessageTextDocuments(limit: 2)
      func key(_ text: String) -> MessageTextDocumentKey {
        .init(text: text, piece: 0, style: Fix.style, linked: [])
      }
      var built = 0
      let orig = cache.document(for: key("Visible")) {
        built += 1
        return Fix.document("Visible")
      }
      let sameCached = cache.document(for: key("Visible")) { Fix.document("Visible") } === orig
      _ = cache.prepare(for: key("Distant")) { Fix.document("Distant") }
      _ = cache.prepare(for: key("Visible"), forDisplay: true) { orig }
      _ = cache.prepare(for: key("New")) { Fix.document("New") }
      let boldStyle = MessageTextStyle(
        environment: NativeViewContext().setting(\.legibilityWeight, .bold), code: MessageCodeFont()
      )
      var boldBuilder = MessageTextBuilder(palette: MessageTextPalette(boldStyle))
      let boldDoc = boldBuilder.document(MarkdownParser.parse("Plain **strong** `inline`."))
      let regDoc = Fix.document("Plain **strong** `inline`.")
      let boldFont = try #require(Fix.font(at: "Plain", in: boldDoc.text))
      let regFont = try #require(Fix.font(at: "Plain", in: regDoc.text))
      let mathBlocks = MarkdownParser.parse(
        "Area \\(x^2\\) here.\n\n## Heading \\(x^2\\)\n\n| A |\n| --- |\n| \\(x^2\\) |")
      let cgCtx = try #require(
        unsafe CGContext(
          data: nil, width: 40, height: 36, bitsPerComponent: 8, bytesPerRow: 0,
          space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      var mathBuilder = MessageTextBuilder(palette: MessageTextPalette(Fix.style))
      mathBuilder.typesetMath = [
        "x^2": RenderedRichBlock(
          image: try #require(cgCtx.makeImage()), scale: 2, size: CGSize(width: 20, height: 18),
          baseline: 14)
      ]
      let mathText = mathBuilder.document(mathBlocks).text
      let spot = Fix.offset(of: "\u{FFFC}", in: mathText)
      let mark = try #require(
        Fix.value(.messageMath, at: spot, in: mathText, as: MessageMathMark.self))
      #expect(
        kinds == ["text 1", "math", "text 1", "code mermaid"]
          && MessageTextSplit(
            MarkdownParser.parse("Intro.\n\n- item\n\n  $$\n  x^2\n  $$\n\nOutro."), ramp: Fix.ramp
          ).pieces.count == 3 && sameCached && built == 1 && cache.cached(key("Visible")) === orig
          && cache.cached(key("Distant")) == nil && !Fix.style.hasSameLook(as: boldStyle)
          && Fix.weight(of: boldFont) > Fix.weight(of: regFont)
          && MarkdownBlock.inlineMath(in: mathBlocks) == ["x^2"] && spot == 5 && mark.baseline == 14
          && mark.size == CGSize(width: 20, height: 18)
          && mathText.messageCopyText(in: NSRange(location: 0, length: mathText.length))
            .hasPrefix("Area x² here.\n")
      )
    }

    @Observable fileprivate final class Streamed {
      var text: String
      var isStreaming = true
      init(_ text: String) { self.text = text }
    }

    @Test func streamingRemeasureAndPoolReuse() async throws {
      func host(_ answer: Streamed) -> NSView {
        ObservedSlot(
          { MarkdownView(answer.text, isStreaming: answer.isStreaming) },
          apply: { input, slot in
            slot.mount(
              make: { input.makeView(in: .init()) }, update: { input.update($0, in: .init()) })
          })
      }
      func color(of word: String, in view: MessageTextContentView) throws -> NSColor? {
        Fix.value(
          .foregroundColor, at: word,
          in: try #require(view.textView.textContentStorage?.attributedString), as: NSColor.self)
      }
      let answer = Streamed("First paragraph")
      let splitAnswer = Streamed("Intro.\n\n$$\nx^2\n$$\n\nAfter")
      try await withSlot(host(answer), width: 520, height: 700) { screen in
        let view = try #require(Fix.contentViews(in: screen).first)
        let initialH = view.frame.height
        #expect(view.isStreaming && view.textView.string == "First paragraph")
        answer.text = "First paragraph.\n\nSecond: " + String(repeating: "more words ", count: 20)
        await screen.settleTasks()
        #expect(Fix.contentViews(in: screen).first === view && view.frame.height > initialH)
        answer.text += "\n\n```swift\nlet a = 1"
        await screen.settleTasks()
        let (openLet, openRhs) = (try color(of: "let", in: view), try color(of: "a = 1", in: view))
        #expect(openLet == openRhs)
        (answer.text, answer.isStreaming) = (answer.text + "\n```", false)
        await screen.settleTasks()
        let letColor = try color(of: "let", in: view)
        let rhsColor = try color(of: "a = 1", in: view)
        #expect(
          Fix.contentViews(in: screen).first === view && !view.isStreaming && letColor != rhsColor
            && view.subviews.contains { $0 is MessageCodeHeaderView })
        screen.show(host(splitAnswer))
        let views = Fix.contentViews(in: screen)
        let intro = try #require(views.first)
        let passes = intro.layoutPasses
        splitAnswer.text += " and more"
        await screen.settleTasks()
        #expect(
          views.map(\.textView.string) == ["Intro.", "After"] && intro.layoutPasses == passes
            && Fix.contentViews(in: screen).last?.textView.string == "After and more")
      }
      let sBuilder = MessageTextStreamBuilder(palette: MessageTextPalette(Fix.style))
      let history = "# Heading\n\n> Quoted\n\n```sh\necho example\n```\n\n"
      let firstDoc = sBuilder.document(MarkdownParser.parse(history + "Open"))
      let streamView = MessageTextContentView(document: firstDoc, isStreaming: true)
      func checkMeasure(_ width: CGFloat, _ next: MessageTextDocument, from start: Int) {
        #expect(
          streamView.measurement(for: width)
            == MessageTextContentView(document: next).measurement(for: width)
            && streamView.fragmentFit.measuredFrom == start)
      }
      checkMeasure(240, firstDoc, from: 0)
      let wrapDoc = sBuilder.document(
        MarkdownParser.parse(history + String(repeating: "Open line ", count: 30)))
      streamView.show(wrapDoc, isStreaming: true)
      checkMeasure(240, wrapDoc, from: firstDoc.tailStart)
      checkMeasure(480, wrapDoc, from: 0)
      let editedDoc = sBuilder.document(MarkdownParser.parse("A replacement 🙂\n\nNew tail"))
      streamView.show(editedDoc, isStreaming: true, continuesStream: false)
      checkMeasure(480, editedDoc, from: 0)
    }

    @Test func closedPrefixAndViewPoolReuse() throws {
      let origin = MessageTextClosedPrefix.Origin()
      let origAttr = NSMutableAttributedString(string: "One\nOpen this\nTail")
      let keyAttr = NSAttributedString.Key("link-target")
      origAttr.addAttribute(
        keyAttr, value: "https://example.org/old", range: NSRange(location: 9, length: 4))
      let updAttr = NSMutableAttributedString(attributedString: origAttr)
      updAttr.addAttribute(
        keyAttr, value: "https://example.org/new", range: NSRange(location: 9, length: 4))
      let pref = MessageTextClosedPrefix(length: 14, origin: nil)
      let poolDoc = Fix.document(String(repeating: "Words wrap across. ", count: 12))
      let (hostA, hostB) = (MessageTextHostView(), MessageTextHostView())
      hostA.show(poolDoc, fillsWidth: true) { _ in }
      let (madeBefore, content) = (MessageTextViews.shared.made, try #require(hostA.content))
      _ = hostA.fittingSize(for: 500)
      hostA.releaseContent()
      hostB.show(poolDoc, fillsWidth: true) { _ in }
      _ = hostB.fittingSize(for: 500)
      defer { hostB.releaseContent() }
      var darkBuilder = MessageTextBuilder(
        palette: MessageTextPalette(
          MessageTextStyle(
            environment: NativeViewContext().setting(\.colorScheme, .dark),
            code: MessageCodeFont())))
      let pool = MessageTextViews(limit: 8)
      pool.checkIn(pool.checkOut(Fix.document("Words")))
      let idleBefore = pool.idleCount
      _ = pool.checkOut(darkBuilder.document(MarkdownParser.parse("Words")))
      #expect(
        MessageTextClosedPrefix(length: 3, origin: origin).unchangedLength(
          from: NSAttributedString(string: "🙂\nOne"),
          to: NSAttributedString(string: "🙂\nOne grows"), with: .init(length: 6, origin: origin),
          upTo: 8) == 3
          && pref.unchangedLength(from: origAttr, to: updAttr, with: pref, upTo: .max) == 4
          && pref.unchangedLength(from: origAttr, to: origAttr, with: pref, upTo: .max) == 14
          && hostB.content === content && MessageTextViews.shared.made == madeBefore
          && content.layoutPasses == 1 && idleBefore == 1 && pool.idleCount == 0)
    }

    @Test func codeWrapOverflowAndLinks() async throws {
      final class ScrollSpy: NSResponder {
        var scrolls = 0
        override func scrollWheel(with event: NSEvent) { scrolls += 1 }
      }
      let longCode =
        "```swift\nlet a = \"\(String(repeating: "longIdentifier ", count: 30))\"\nlet b = 2\n```"
      try await withTranscript(width: 500, height: 600) {
        MessageMarkdown(text: longCode).makeView(in: $0)
      } run: { wrapScreen in
        let codeView = try #require(Fix.contentViews(in: wrapScreen).first)
        let header = try codeView.firstSubview(MessageCodeHeaderView.self)
        let wrappedH = codeView.frame.height
        #expect(header.wrapsLines && codeView.overflows.isEmpty)
        try wrapScreen.click(header.wrapButton)
        wrapScreen.settle()
        let overflow = try #require(codeView.overflows.values.first)
        #expect(
          !header.wrapsLines && overflow.contentWidth > overflow.bounds.width
            && overflow.textView.string.contains("let b = 2"))
        let (spy, prevResp) = (ScrollSpy(), unsafe overflow.nextResponder)
        unsafe overflow.nextResponder = spy
        defer { unsafe overflow.nextResponder = prevResp }
        func wheel(_ across: Int32, _ down: Int32) -> NSEvent? {
          CGEvent(
            scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: down,
            wheel2: across, wheel3: 0
          ).flatMap(NSEvent.init(cgEvent:))
        }
        overflow.scrollWheel(with: try #require(wheel(0, -40)))
        overflow.scrollWheel(with: try #require(wheel(-60, 0)))
        try wrapScreen.click(header.wrapButton)
        wrapScreen.settle()
        #expect(
          spy.scrolls == 1 && header.wrapsLines && codeView.overflows.isEmpty
            && abs(codeView.frame.height - wrappedH) < 1)
      }
      let addr = "https://example.com/first"
      let hosted = LinkedTextScreen({
        NativeStack(
          insets: .init(40),
          views: [MessageMarkdown(text: "Plain, then [the site](\(addr)), more.").makeView(in: $0)])
      })
      defer { hosted.screen.close() }
      let linkContent = try #require(Fix.contentViews(in: hosted.screen).first)
      let link = try #require(linkContent.linkRects.first)
      let center = linkContent.textView.convert(link.rect.center, to: hosted.screen.host)
      let beside = linkContent.textView.convert(
        CGPoint(x: link.rect.minX - 30, y: link.rect.midY), to: hosted.screen.host)
      let clickedCenter = try hosted.openedByClicking(center)
      let clickedBeside = try hosted.openedByClicking(beside)
      NSCursor.arrow.set()
      linkContent.textView.mouseMoved(with: try hosted.moved(to: center))
      #expect(
        link.url.absoluteString == addr && linkContent.textView.isSelectable
          && !linkContent.textView.isEditable && clickedCenter == [addr] && clickedBeside.isEmpty
          && NSCursor.current == NSCursor.pointingHand)
      hosted.show { MarkdownView("plain words [the site](\(addr)) more words").makeView(in: $0) }
      let dragRect = try #require(hosted.linkRects.first)
      try hosted.screen.dragSelection(
        from: CGPoint(x: dragRect.minX - 20, y: dragRect.midY),
        to: CGPoint(x: dragRect.maxX + 20, y: dragRect.midY))
      let editor = try #require(hosted.screen.window.firstResponder as? NSTextView)
      let selected = try #require(
        Range(editor.selectedRange(), in: editor.string).map { editor.string[$0] })
      #expect(selected.contains("the site") && hosted.opened.isEmpty)
      hosted.screen.window.setContentSize(NSSize(width: 260, height: 500))
      hosted.show {
        MarkdownView(
          "Read [a link with enough words in it to run on to a second line](\(addr)) first."
        ).makeView(in: $0)
      }
      try #require(hosted.linkRects.count >= 2)
      for rect in hosted.linkRects {
        let hits = try hosted.openedByClicking(rect.center)
        #expect(hits == [addr])
      }
    }

    @Test func prewarmConcurrencyCitationsAndRaster() async throws {
      let prewarm = MessageTextPrewarm(limit: 8)
      prewarm.offer(Self.sampleAnswer)
      prewarm.note(palette: MessageTextPalette(Fix.style), width: 500)
      let key = MessageTextDocumentKey(
        text: Self.sampleAnswer, piece: 0, style: Fix.style, linked: [])
      var ready: MessageTextDocument?
      for _ in 0..<400 where ready == nil {
        ready = prewarm.takeDocument(for: key)
        if ready == nil { try await Task.sleep(for: .milliseconds(10)) }
      }
      let (doc, built) = (try #require(ready), Fix.document(Self.sampleAnswer))
      let tally = Mutex((running: 0, most: 0, done: [] as [String]))
      let queue = MessageTextPrewarmQueue<Int>(limit: 8, workers: 3) { text, _, _ in
        tally.withLock {
          $0.running += 1
          $0.most = max($0.most, $0.running)
        }
        Thread.sleep(forTimeInterval: 0.05)
        tally.withLock {
          $0.running -= 1
          $0.done.append(text)
        }
      }
      queue.setContext(1) { _ in false }
      queue.prioritize(["a", "b", "c", "d"], at: [0, 1, 2, 3])
      for _ in 0..<200 where tally.withLock({ $0.done.count }) < 4 {
        try await Task.sleep(for: .milliseconds(10))
      }
      let stats = tally.withLock { ($0.done.count, $0.most) }
      queue.prioritize(["a"], at: [0])
      queue.offer("b")
      let citeDoc = Fix.document("🌿 [Notes](docs/missing.md:7) and [Web](https://example.com).")
      let citeRaster = MessageTextRaster.make(citeDoc.run, width: 410, scale: 2, style: rasterStyle)
      let area = try #require(citeRaster.fileAreas.first)
      let citeView = MessageTextContentView(document: citeDoc)
      var copied: [String] = []
      citeView.copyFileCitation = { copied.append($0) }
      _ = citeView.measurement(for: 410)
      let item = try #require(citeView.textView.fileMenu?(area.rect.center)?.items.first)
      let itemAction = try #require(item.action)
      let firstLink = try #require(citeRaster.links.first)
      let drawn = MessageTextRaster.make(built.run, width: 500, scale: 2, style: rasterStyle)
      let liveMeasure = MessageTextContentView(document: built).measurement(for: 500)
      func smallRaster(_ text: String) -> MessageTextRaster {
        MessageTextRaster.make(Fix.document(text).run, width: 300, scale: 1, style: rasterStyle)
      }
      let one = smallRaster("One line.")
      let rasters = MessageTextRasters(byteLimit: one.byteCount * 2)
      let keys = (0..<3).map { MessageTextRasterKey(document: UInt64($0), width: 300, scale: 1) }
      rasters.store(one, for: keys[0])
      rasters.store(smallRaster("Two."), for: keys[1])
      _ = rasters.raster(for: keys[0])
      rasters.store(smallRaster("Three."), for: keys[2])
      let rView = MessageTextRasterView(document: built, raster: drawn)
      rView.frame = CGRect(x: 0, y: 0, width: 500, height: drawn.size.height)
      rView.layoutSubtreeIfNeeded()
      rView.releaseBitmap()
      let wasReleased = rView.isReleased && rView.raster.surface == nil
      rView.show(drawn)
      let live = rView.activate()
      let wasLive = !rView.isReleased && rView.raster === drawn && rView.live === live
      rView.deactivate()
      #expect(
        doc.text.string == built.text.string && doc.takePreparedLayout() == nil
          && MessageTextContentView(document: doc).fittingSize(for: 500, fillsWidth: true)
            == MessageTextContentView(document: built).fittingSize(for: 500, fillsWidth: true)
          && stats.0 == 4 && stats.1 > 1 && queue.pendingTexts.isEmpty
          && area.path == "docs/missing.md:7" && item.title == "Copy Path"
          && citeView.link(at: area.rect.center) == nil
          && NSApplication.shared.sendAction(itemAction, to: item.target, from: item) == true
          && copied == ["docs/missing.md:7"] && citeView.fileMenu(at: firstLink.rect.center) == nil
          && drawn.size
            == MessageTextSize(height: liveMeasure.height, usedWidth: liveMeasure.usedWidth)
          && rasters.contains(keys[0]) && !rasters.contains(keys[1]) && rasters.contains(keys[2])
          && wasReleased && rView.raster.links == drawn.links && wasLive
          && live.frame == rView.bounds && rView.live == nil)
    }
  }

  @MainActor
  @Suite(
    "Code blocks, rich blocks, images, cited links & CLI rendering", .serialized,
    .timeLimit(.minutes(1)))
  struct MarkdownBlocksAndRichRenderTests {
    private typealias Fix = MessageTextFixture
    private let renderer = RichBlockRenderer.shared

    @Test func codeBlockStreamingAndDownload() async throws {
      try await withScratchDefaults("code-wrap") { defaults in
        defaults.set(true, forKey: codeBlockWordWrapKey)
        let ctx = NativeViewContext().setting(\.settingsDefaults, defaults)
        let output =
          (["🐈\t" + String(repeating: "long line ", count: 45)] + (1...72).map { "line \($0)" })
          .joined(separator: "\n")
        let codeView = CodeBlockView(code: output, language: nil, maxLines: 30).makeView(in: ctx)
        try await withSlot(NativeStack(views: [codeView]), width: 280, height: 700) { screen in
          let panel = try screen.first(MacCodeBlock.Panel.self)
          let header = try panel.firstSubview(MessageCodeHeaderView.self)
          let (text, vis) = (panel.textView, panel.scroll.contentView)
          #expect(
            text.string == output && text.isSelectable && !text.isEditable
              && panel.frame.height < text.frame.height
              && abs(text.frame.width - vis.bounds.width) < 1)
          try screen.click(header.wrapButton)
          #expect(
            !defaults.bool(forKey: codeBlockWordWrapKey) && text.frame.width > 2 * vis.bounds.width)
          vis.scroll(to: CGPoint(x: 120, y: 90))
          #expect(vis.bounds.minX > 0 && vis.bounds.minY > 0)
          try screen.click(header.wrapButton)
          let sel = NSRange(location: 0, length: 2)
          text.setSelectedRange(sel)
          let updated = output + "\u{301}\ncomplete"
          CodeBlockView(code: updated, language: nil, maxLines: 30).update(codeView, in: ctx)
          screen.settle()
          text.copy(nil)
          #expect(
            vis.bounds.minX == 0 && header.wrapsLines && screen.allViews.contains(panel)
              && text.string == updated && text.selectedRange() == sel && copiedText() == "🐈")
          try screen.click(header.copyButton)
          #expect(copiedText() == updated && header.copyButton.accessibilityLabel() == "Copied")
          CodeBlockView(code: "different\nresult", language: nil, maxLines: 30).update(
            codeView, in: ctx)
          screen.settle()
          #expect(text.selectedRange().length == 0 && text.string == "different\nresult")
          let openCtx = NativeViewContext().setting(\.markdownBlockIsOpen, true)
          let first = "let a = \"🛠\""
          let card = MarkdownBlockView(block: .code(language: "swift", code: first)).makeView(
            in: openCtx)
          screen.show(card)
          let cardPanel = try screen.first(MacCodeBlock.Panel.self)
          let storage = try #require(unsafe cardPanel.textView.textStorage)
          let emoji = NSRange(try #require(first.range(of: "🛠")), in: first)
          cardPanel.textView.setSelectedRange(emoji)
          let plainColor =
            unsafe storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
          let full = first + "\nlet b = 2"
          #expect(
            MarkdownBlockView(block: .code(language: "swift", code: full)).makeView(
              in: openCtx, reusing: card) === card)
          screen.settle()
          #expect(
            cardPanel.textView.string == full && cardPanel.textView.selectedRange() == emoji
              && MarkdownBlockView(block: .code(language: "swift", code: full)).makeView(
                in: .init(), reusing: card) === card
          )
          screen.settle()
          let kwColor =
            unsafe storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
          #expect(
            kwColor != nil && kwColor != plainColor && cardPanel.textView.selectedRange() == emoji)
          try screen.expectShows("Swift")
          let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "md-exp-\(UUID().uuidString)", isDirectory: true)
          try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
          defer { try? FileManager.default.removeItem(at: dir) }
          let codeURL = dir.appendingPathComponent("snippet.swift")
          SystemSideEffects.reset()
          SystemSideEffects.answer(panel: .OK, panelURL: codeURL)
          screen.show(
            CodeBlockView(code: "let a = 1", language: "swift").makeView(
              in: NativeViewContext(view: screen.host).setting(\.flattensGlass, true)))
          try screen.clickButton(id: "markdown.code.download")
          let wrote = await screen.waitUntil {
            (try? String(contentsOf: codeURL, encoding: .utf8)) == "let a = 1"
          }
          #expect(
            wrote && SystemSideEffects.record.panelCount == 1
              && SystemSideEffects.record.alertMessages.isEmpty)
        }
      }
    }

    @Test func hostileInputsPromptCommandsAndCLIMarkdown() throws {
      let deepQuote = String(repeating: "> ", count: MarkdownParser.maxNesting + 4) + "bottom"
      var (blocks, depth) = (MarkdownParser.parse(deepQuote), 0)
      while case .quote(let inner)? = blocks.first {
        blocks = inner
        depth += 1
      }
      let hostile = [
        "",
        "\u{202E}مرحبا بالعالم שלום עולם 👩‍👩‍👧‍👦🏳️‍🌈 e\u{0301}\u{0327}\u{0323} Z\u{0334}\u{0335}\u{0336}",
        "first line\nsecond\tline\r\n\n\t\ttail\u{0}end", String(repeating: "W", count: 10_000),
        deepQuote, String(repeating: "*", count: 5_000), String(repeating: "`", count: 5_000),
        "```\nnever closed", "\\(" + String(repeating: "\\frac{", count: 500),
        "![](data:image/svg+xml;base64,PHN2Zz4=)", "<script>alert(1)</script>", "\u{0}\u{1}\u{2}",
      ]
      let slot = ViewSlot(NSView())
      try withWindow(slot, width: 420, height: 700) { screen in
        for src in hostile {
          slot.content = NativeScrollPane(content: MarkdownView(src).makeView())
          screen.settle(0.01)
        }
        let ctx = NativeViewContext(view: screen.host).setting(\.flattensGlass, true)
        slot.show(
          CLIStyledMarkdown(
            text:
              "# Title\n\nfirst line\nsecond line\n\n- [x] done\n- [ ] open\n\n> quoted\n> more\n\n```swift\nlet answer = 42\n```\n\n![a chart](./chart.png)\n\n$$x^2$$"
          ).makeView(in: ctx), on: screen)
        try screen.expectShows(
          "# Title", "first line", "second line", "\u{2611}", "\u{2610}", "quoted", "more",
          "let answer", "[Image: a chart]", "x\u{00B2}")
        slot.show(
          CLIStyledMarkdown(text: "```swift\nlet answer = 42\n```", isStreaming: true).makeView(
            in: ctx), on: screen)
        try screen.expectShows("let answer")
      }
      let cmds = [
        SlashCommand(name: "review"), SlashCommand(name: "lint", prefix: "$", isSkill: true),
      ]
      for plain in ["/unknown thing", "please /review", "/reviewer"] {
        #expect(PromptCommand.marked(plain, commands: cmds) == plain)
      }
      guard
        case .paragraph(let cmdPara) = try #require(
          MarkdownParser.parse(PromptCommand.marked("/review it", commands: cmds)).first)
      else {
        Issue.record("not paragraph")
        return
      }
      let cmdDoc = Fix.document(PromptCommand.marked("/review the store", commands: cmds))
      let tint = SRGB(red: 1, green: 0.5, blue: 0)
      let cliBuild = CLITextBuilder.build(
        .prompt("/review the store"),
        style: CLITextStyle(
          points: CGFloat(TranscriptAppearance.defaultFontSize), scale: 2,
          palette: CLIPalette(theme: .nord, dark: true, increasedContrast: false),
          promptCommands: cmds, commandTint: tint))
      #expect(
        depth == MarkdownParser.maxNesting
          && PromptCommand.marked("/review the store", commands: cmds)
            == "[/review](omnigent-command:) the store"
          && PromptCommand.marked("$lint src", commands: cmds) == "[$lint](omnigent-command:) src"
          && String(cmdPara.characters) == "/review it"
          && cmdPara.runs.allSatisfy { $0.link == nil }
          && cmdPara.runs[PromptCommandAttribute.self].filter { $0.0 == true }.map {
            String(cmdPara[$0.1].characters)
          } == ["/review"]
          && Fix.value(.foregroundColor, at: 1, in: cmdDoc.text, as: NSColor.self)
            == MessageTextPalette(Fix.style).accent
          && Fix.value(.link, at: 1, in: cmdDoc.text, as: URL.self) == nil
          && (unsafe cliBuild.text.attribute(.foregroundColor, at: 1, effectiveRange: nil)
            as? NSColor) == tint.platformColor
      )
    }

    @Test func richBlockRenderingFallbacksAndRecovery() async throws {
      let display = RichBlockRequest(
        kind: .math(display: true, size: 15), source: "x = \\frac{-b \\pm \\sqrt{b^2-4ac}}{2a}")
      let typeset = try await renderer.render(display)
      let inline = try await renderer.render(
        .init(kind: .math(display: false, size: 15), source: "x_i^2"))
      let flow = try await renderer.render(
        .init(
          kind: .mermaid(dark: false),
          source: "graph TD\n  A[Start] --> B{Ready?}\n  B -->|Yes| C[Ship]\n  B -->|No| D[Fix]"))
      let (badTex, cachedDiag) = ("\\frac{1}{", "graph LR; A-->|Done|B")
      await #expect(throws: RichBlockError.self) {
        try await renderer.render(.init(kind: .math(display: true, size: 15), source: badTex))
      }
      do {
        _ = try await renderer.render(.init(kind: .mermaid(dark: true), source: "graph TD\nA -->"))
        Issue.record("broken diagram rendered")
      } catch let RichBlockError.invalidSource(msg) { #expect(!msg.isEmpty) }
      let req = RichBlockRequest(kind: .math(display: true, size: 15), source: "x")
      _ = try await renderer.render(req)
      renderer.webViewWebContentProcessDidTerminate(WKWebView())
      let recovered = try await renderer.render(req)
      func packed(_ bytes: [UInt8]) throws -> Data {
        // swiftlint:disable:next legacy_objc_type
        try (Data(bytes) as NSData).compressed(using: .lzma) as Data
      }
      let unpacked = try RichBlockRenderer.unpackMermaid(try packed(Array("graph".utf8)))
      #expect(throws: (any Error).self) { try RichBlockRenderer.unpackMermaid(Data([1, 2, 3])) }
      #expect(throws: RichBlockError.unavailable("diagram")) {
        try RichBlockRenderer.unpackMermaid(try packed([0xFF, 0xFE]))
      }
      let emptyDir = tempURL("rich-\(UUID())")
      try FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: emptyDir) }
      let missing = RichBlockRenderer(resources: try #require(Bundle(url: emptyDir)))
      await #expect(throws: RichBlockError.unavailable("math and diagram")) {
        try await missing.render(req)
      }
      #expect(
        typeset.size.width > 100 && typeset.size.height > 30 && renderer.cached(display) != nil
          && typeset.image.width >= Int(typeset.size.width) && inline.baseline > 0
          && inline.baseline < inline.size.height && flow.size.width > 100 && flow.size.height > 100
          && recovered.size.width > 0 && unpacked == "graph" && missing.cached(req) == nil)
      _ = try await renderer.render(.init(kind: .mermaid(dark: false), source: cachedDiag))
      try await withSlot(width: 700, height: 500) { screen in
        let flat = NativeViewContext(view: screen.host).setting(\.flattensGlass, true)
        screen.show(
          MathBlockView(tex: "x^2").makeView(in: flat.setting(\.markdownBlockIsOpen, true)))
        try screen.expectShows("x\u{00B2}")
        screen.show(MathBlockView(tex: badTex).makeView(in: flat))
        await #expect(throws: RichBlockError.self) {
          try await renderer.render(
            .init(kind: .math(display: true, size: TypeRamp.defaultBody), source: badTex))
        }
        try await screen.letTasksRun(passes: 20)
        try screen.expectShows(MathText.unicode(badTex))
        screen.show(MermaidBlockView(source: "graph TD; A-->B").makeView(in: flat))
        #expect(try await screen.waitUntil { try screen.shows("Diagram") })
        let btns = { screen.controlFrames(including: { $0 is NSButton }) }
        #expect(btns().count == 4)
        try screen.click(btns()[2].center)
        #expect(copiedText() == "graph TD; A-->B")
        try screen.click(btns()[0].center)
        try screen.expectShows("graph TD; A-->B", "Show Diagram")
        try screen.click(btns()[btns().count - 1].center)
        try screen.expectShows(hidden: ["Show Diagram"])
        try screen.click(btns()[1].center)
        #expect(screen.window.attachedSheet != nil)
        if let sheet = screen.window.attachedSheet { screen.window.endSheet(sheet) }
        screen.settle()
        screen.show(MermaidBlockView(source: "graph TD; A--").makeView(in: flat))
        #expect(
          try await screen.waitUntil {
            try screen.shows("Mermaid couldn\u{2019}t render this diagram")
          })
        try screen.expectShows("graph TD; A--")
        screen.show(
          MermaidBlockView(source: cachedDiag).makeView(
            in: flat.setting(\.colorScheme, .light).setting(\.markdownBlockIsOpen, true)))
        try await letTasksRun(screen)
        try screen.expectShows(cachedDiag, hidden: ["Diagram"])
      }
    }

    @Test func citedFilesLoadedImageAndCaches() async throws {
      var (listed, opened, reads, imgOpened):
        ([String], [WorkspaceFileTarget], [String], [String]) = ([], [], [], [])
      let owner = EditedValue(false)
      let fileLinks = WorkspaceFileLinks(
        root: { "/home/u/ws" }, home: { "/home/u" },
        listFolder: {
          listed.append($0)
          return WorkspaceFolderListing(files: ["a.ts"])
        }, open: { opened.append($0) })
      let imgLinks = WorkspaceFileLinks(
        root: { "/main" }, home: { "/home" }, canBrowseHost: { owner.value },
        listFolder: { _ in WorkspaceFolderListing(files: []) },
        readImage: {
          reads.append("workspace \($0)")
          return Data([1])
        },
        readFamilyImage: {
          reads.append("family \($0)")
          return Data([2])
        }, open: { imgOpened.append($0.path) })
      let badImagesOK =
        imgLinks.imageTarget("./chart.PNG") == WorkspaceFileTarget(path: "chart.PNG")
        && ["../chart.png", "/worker/chart.png", "diagram.svg", "notes.md"].allSatisfy {
          imgLinks.imageTarget($0) == nil
        }
      owner.value = true
      let target = try #require(imgLinks.imageTarget("/worker/chart.png"))
      imgLinks.open(target)
      owner.value = false
      imgLinks.open(target)
      let (mainImg, workerImg) = (
        try await imgLinks.image(at: "/main/chart.png"),
        try await imgLinks.image(at: "/worker/chart.png")
      )
      await #expect(throws: WorkspaceImageError.self) {
        try await imgLinks.image(at: "/worker/../chart.png")
      }
      let pixel = try #require(
        Data(
          base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
        ))
      var resume: CheckedContinuation<Data, Never>?
      defer { resume?.resume(returning: pixel) }
      func makeImg(_ id: String) -> LoadedImageView {
        LoadedImageView(
          id: id, alt: id,
          load: {
            if id == "pending" { return await withCheckedContinuation { resume = $0 } }
            return pixel
          }, unavailable: { contentLabel($0, font: .systemFont(ofSize: 14)) })
      }
      let root = makeImg("first").makeView(in: .init())
      try await withSlot(
        MarkdownView("[src/a.ts](src/a.ts)").makeView(
          in: NativeViewContext().setting(\.workspaceFileLinks, fileLinks)), width: 320, height: 160
      ) { screen in
        try await letTasksRun(screen)
        try screen.click(CGPoint(x: 12, y: 10))
        screen.show(root)
        let ready = { (try? screen.button("chat-image-preview", visibleOnly: true)) != nil }
        let ready1 = await screen.waitUntil(ready)
        try screen.clickButton(id: "chat-image-preview", visibleOnly: true)
        let firstTitle = screen.window.attachedSheet?.title
        let reusedPending = makeImg("pending").makeView(in: .init(), reusing: root) === root
        let cleared = await screen.waitUntil { resume != nil && screen.window.attachedSheet == nil }
        let reusedLatest = makeImg("latest").makeView(in: .init(), reusing: root) === root
        let ready2 = await screen.waitUntil(ready)
        resume?.resume(returning: Data())
        resume = nil
        try await letTasksRun(screen)
        try screen.clickButton(id: "chat-image-preview", visibleOnly: true)
        #expect(
          listed == ["src"] && opened == [WorkspaceFileTarget(path: "src/a.ts")] && badImagesOK
            && imgOpened == ["/worker/chart.png"] && mainImg == Data([1]) && workerImg == Data([2])
            && reads == ["workspace chart.png", "family /worker/chart.png"] && ready1
            && firstTitle == "first" && reusedPending && cleared && reusedLatest && ready2
            && screen.window.attachedSheet?.title == "latest")
      }
      let cache = ScopedImageCache(maxImages: 2, maxBytes: 32)
      let page = cache.retain(["viewer"])
      var cacheReads: [String] = []
      for name in ["first", "second", "first", "third", "first", "second"] {
        _ = try await cache.image(name, on: page) {
          cacheReads.append(name)
          return Data(repeating: 1, count: 2)
        }
      }
      cache.release(page)
      let (scoped, started, release) = (ScopedImageCache(), AsyncGate(), AsyncGate())
      let oldPage = scoped.retain(["viewer"])
      let stale = Task {
        try await scoped.image("asset", on: oldPage) {
          started.open()
          await release.wait()
          return Data([1])
        }
      }
      await started.wait()
      scoped.release(oldPage)
      let nextPage = scoped.retain(["viewer"])
      release.open()
      await #expect(throws: CancellationError.self) { try await stale.value }
      let loaded = try await scoped.image("asset", on: nextPage) { Data([2]) }
      #expect(cacheReads == ["first", "second", "third", "second"] && loaded == Data([2]))
      scoped.release(nextPage)
    }
  }
#elseif os(iOS)
  @MainActor @Suite("A live UIKit Markdown run")
  struct MobileMessageRunTests {
    @Test func selectedPrefix() throws {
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
      #expect(
        view.contentSizeThatFits(width: 180).height > initial.height && text.copiedText == "Select")
      view.control.releaseContent()
      #expect(text.text.isEmpty && view.control.fittingSize(for: 180) == nil)
    }
  }
#endif
