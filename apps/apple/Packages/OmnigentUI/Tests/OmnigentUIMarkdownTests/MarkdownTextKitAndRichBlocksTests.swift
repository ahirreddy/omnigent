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
  extension NSView {
    func frameIn(_ dst: NSView? = nil) -> CGRect { convert(bounds, to: dst) }
    func subviewsOf<View: NSView>(_ type: View.Type) -> [View] {
      subviews.compactMap { $0 as? View }
    }
  }
  extension NSFont {
    func has(_ trait: NSFontDescriptor.SymbolicTraits) -> Bool {
      fontDescriptor.symbolicTraits.contains(trait)
    }
  }
  extension OffscreenWindow {
    func dragSelection(from start: CGPoint, to end: CGPoint) throws {
      func evt(_ type: NSEvent.EventType, _ pos: CGPoint, _ delay: TimeInterval) throws -> NSEvent {
        try mouseEvent(type, location: host.convert(pos, to: nil), delay: delay)
      }
      nonisolated(unsafe) let rest = [
        try evt(.leftMouseDragged, pos((start.x + end.x) / 2, (start.y + end.y) / 2), 0.03),
        try evt(.leftMouseDragged, end, 0.04), try evt(.leftMouseUp, end, 0.05),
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
  @MainActor func copyText(_ attr: NSAttributedString) -> String {
    attr.messageCopyText(in: rng(0, attr.length))
  }
  @MainActor func axLinks(in field: NSTextField) -> [any NSAccessibilityProtocol] {
    field.cell?.accessibilityChildren()?.compactMap { $0 as? any NSAccessibilityProtocol } ?? []
  }
  @MainActor func axRect(_ elem: any NSAccessibilityProtocol, in win: NSWindow, to view: NSView)
    -> CGRect
  {
    view.convert(win.convertFromScreen(elem.accessibilityFrame()), from: nil)
  }

  @MainActor final class LinkedTextScreen {
    let screen: OffscreenWindow<NSView>
    private let slot = ViewSlot(NSView())
    private let log = HostLog()
    var opened: [String] { log.entries }
    init(_ makeView: @MainActor (NativeViewContext) -> NSView, width: CGFloat = 700) {
      screen = OffscreenWindow(slot, width: width, height: 500)
      show(makeView)
    }
    func show(_ makeView: @MainActor (NativeViewContext) -> NSView) {
      var ctx = NativeViewContext(view: screen.host)
      (ctx.flattensGlass, ctx.openURL) = (true, { [log] in log.add($0.absoluteString) })
      slot.show(makeView(ctx), on: screen)
      _ = (screen.window.makeKey(), NSCursor.arrow.set())
    }
    var linkRects: [CGRect] {
      MessageTextFixture.contentViews(in: screen).flatMap { view in
        view.linkRects.map { view.textView.convert($0.rect, to: screen.host) }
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
    private func raster(_ doc: MessageTextDocument, width: CGFloat = 500, scale: CGFloat = 2)
      -> MessageTextRaster
    {
      MessageTextRaster.make(doc.run, width: width, scale: scale, style: rasterStyle)
    }
    @Test func documentFormattingListsCodeAndTables() throws {
      let doc = Fix.document(
        "# Title\n\nSome **bold**, *slanted*, `code` and [a link](https://example.com/a).")
      let (txt, url) = (doc.text, try exURL("a"))
      let listDoc = Fix.document("- one\n- two\n  - nested\n\n3. three\n4. four\n\n> quoted").text
      let codeDoc = Fix.document("Before\n\n```swift\nlet a = 1\n\nlet b = 2\n```")
      let off = Fix.offset(of: "let a", in: codeDoc.text)
      func fgCol(_ idx: Int) -> NSColor? {
        Fix.value(.foregroundColor, at: idx, in: codeDoc.text, as: NSColor.self)
      }
      let tblMd = "| Step | Owner | Latency |\n| --- | :---: | ---: |\n| 1 | `team-a` | 40 |"
      let tblDoc = Fix.document(tblMd).text
      let wide = MessageTextSplit(
        parseMD("| Notes |\n| --- |\n| \(rep("wide words ", 60)) |"), ramp: Fix.ramp
      ).pieces
      if case .code("let a = 1\n\nlet b = 2", "swift")? = codeDoc.chrome.values.first {
      } else {
        Issue.record("code")
      }
      if case .block(.table) = wide.first?.content {} else { Issue.record("table") }
      func ind(_ word: String) -> CGFloat? {
        Fix.paragraph(at: Fix.offset(of: word, in: listDoc), in: listDoc)?.headIndent
      }
      #expect(
        txt.string == "Title\nSome bold, slanted, code and a link."
          && Fix.font(at: 0, in: txt)?.pointSize == Fix.ramp.heading(1)
          && Fix.font(at: "bold", in: txt).map {
            abs(Fix.weight(of: $0) - NSFont.Weight.bold.rawValue) < 0.01
          } == true && Fix.font(at: "slanted", in: txt)?.has(.italic) == true
          && Fix.font(at: "code", in: txt)?.has(.monoSpace) == true
          && Fix.value(.link, at: "a link", in: txt, as: URL.self) == url
          && doc.links.map(\.url) == [url]
          && listDoc.string == "\t•\tone\n\t•\ttwo\n\t•\tnested\n\t3.\tthree\n\t4.\tfour\nquoted"
          && (ind("nested") ?? -1) > (ind("two") ?? 999)
          && Fix.value(
            .messageQuotes, at: Fix.offset(of: "quoted", in: listDoc), in: listDoc,
            as: MessageQuoteMarks.self)?.bars.count == 1
          && codeDoc.text.string == "Before\nSwift\nlet a = 1\n\nlet b = 2" && codeDoc.hasWideBlocks
          && fgCol(off) != nil && fgCol(off) != fgCol(off + 4)
          && Fix.font(at: off, in: codeDoc.text)?.has(.monoSpace) == true
          && copyText(tblDoc) == "Step\tOwner\tLatency\n1\tteam-a\t40"
          && Fix.paragraph(at: Fix.offset(of: "team-a", in: tblDoc), in: tblDoc)?.tabStops.map(
            \.alignment) == [.center, .right]
          && MessageTextSplit(parseMD(tblMd), ramp: Fix.ramp).pieces.count == 1 && wide.count == 1)
    }
    @Test func splitCopyTextCacheBoldAndInlineMath() throws {
      let splitMd = "First.\n\n$$\nx^2\n$$\n\nSecond.\n\n```mermaid\ngraph TD\n  A --> B\n```"
      let kinds = MessageTextSplit(parseMD(splitMd), ramp: Fix.ramp).pieces.map {
        switch $0.content {
        case .text(let blocks): "text \(blocks.count)"
        case .block(.math): "math"
        case .block(.code(let lang, _)): "code \(lang ?? "")"
        case .block: "other"
        }
      }
      for (src, exp) in [
        ("- one\n- two\n  - nested\n\n3. three", "one\ntwo\nnested\nthree"),
        ("- [x] done\n- [ ] open", "done\nopen"),
        (
          "Before\n\n```swift\nlet a = 1\n\nlet b = 2\n```\n\nAfter",
          "Before\nlet a = 1\n\nlet b = 2\nAfter"
        ), ("Above\n\n---\n\nBelow", "Above\nBelow"),
        ("| A | B |\n| --- | --- |\n| 1 | 2 |", "A\tB\n1\t2"),
      ] {
        #expect(copyText(Fix.document(src).text).trimmingCharacters(in: .newlines) == exp)
      }
      let cache = MessageTextDocuments(limit: 2)
      func key(_ text: String) -> MessageTextDocumentKey {
        .init(text: text, piece: 0, style: Fix.style, linked: [])
      }
      var built = 0
      let orig = cache.document(for: key("Visible")) {
        also({ built += 1 }, Fix.document("Visible"))
      }
      let sameCached = cache.document(for: key("Visible")) { Fix.document("Visible") } === orig
      _ = cache.prepare(for: key("Distant")) { Fix.document("Distant") }
      _ = cache.prepare(for: key("Visible"), forDisplay: true) { orig }
      _ = cache.prepare(for: key("New")) { Fix.document("New") }
      let boldStyle = MessageTextStyle(
        environment: NativeViewContext().setting(\.legibilityWeight, .bold), code: MessageCodeFont()
      )
      var boldBuilder = MessageTextBuilder(palette: MessageTextPalette(boldStyle))
      let boldDoc = boldBuilder.document(parseMD("Plain **strong** `inline`."))
      let mathBlocks = parseMD(
        "Area \\(x^2\\) here.\n\n## Heading \\(x^2\\)\n\n| A |\n| --- |\n| \\(x^2\\) |")
      let cgCtx = try req(
        unsafe CGContext(
          data: nil, width: 40, height: 36, bitsPerComponent: 8, bytesPerRow: 0,
          space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      var mathBuilder = MessageTextBuilder(palette: MessageTextPalette(Fix.style))
      mathBuilder.typesetMath = [
        "x^2": RenderedRichBlock(
          image: try req(cgCtx.makeImage()), scale: 2, size: CGSize(width: 20, height: 18),
          baseline: 14)
      ]
      let mathText = mathBuilder.document(mathBlocks).text
      let spot = Fix.offset(of: "\u{FFFC}", in: mathText)
      let mark = Fix.value(.messageMath, at: spot, in: mathText, as: MessageMathMark.self)
      #expect(
        kinds == ["text 1", "math", "text 1", "code mermaid"]
          && MessageTextSplit(
            parseMD("Intro.\n\n- item\n\n  $$\n  x^2\n  $$\n\nOutro."), ramp: Fix.ramp
          ).pieces.count == 3 && sameCached && built == 1 && cache.cached(key("Visible")) === orig
          && cache.cached(key("Distant")) == nil && !Fix.style.hasSameLook(as: boldStyle)
          && (Fix.font(at: "Plain", in: boldDoc.text).map(Fix.weight) ?? -1)
            > (Fix.font(at: "Plain", in: Fix.document("Plain **strong** `inline`.").text).map(
              Fix.weight) ?? 99)
          && MarkdownBlock.inlineMath(in: mathBlocks) == ["x^2"] && spot == 5
          && mark?.baseline == 14 && mark?.size == CGSize(width: 20, height: 18)
          && copyText(mathText).hasPrefix("Area x² here.\n"))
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
      func color(_ word: String, in view: MessageTextContentView) throws -> NSColor? {
        Fix.value(
          .foregroundColor, at: word,
          in: try req(view.textView.textContentStorage?.attributedString), as: NSColor.self)
      }
      let answer = Streamed("First paragraph")
      let splitAnswer = Streamed("Intro.\n\n$$\nx^2\n$$\n\nAfter")
      try await withSlot(host(answer), width: 520, height: 700) { win in
        @MainActor func set(_ text: String, streaming: Bool = true) async {
          (answer.text, answer.isStreaming) = (text, streaming)
          await win.settleTasks()
        }
        let view = try req(Fix.contentViews(in: win).first)
        let (initH, startOK) = (
          view.frame.height, view.isStreaming && view.textView.string == "First paragraph"
        )
        await set("First paragraph.\n\nSecond: " + rep("more words ", 20))
        let grewOK = Fix.contentViews(in: win).first === view && view.frame.height > initH
        await set(answer.text + "\n\n```swift\nlet a = 1")
        let openSame = try color("let", in: view) == color("a = 1", in: view)
        await set(answer.text + "\n```", streaming: false)
        let closedDiff = try color("let", in: view) != color("a = 1", in: view)
        let codeOK =
          Fix.contentViews(in: win).first === view && !view.isStreaming && closedDiff
          && view.subviews.contains { $0 is MessageCodeHeaderView }
        win.show(host(splitAnswer))
        let views = Fix.contentViews(in: win)
        let passes = views.first?.layoutPasses
        splitAnswer.text += " and more"
        await win.settleTasks()
        let streamOK =
          startOK && grewOK && openSame && codeOK
          && views.map(\.textView.string) == ["Intro.", "After"] && passes != nil
          && views.first?.layoutPasses == passes
          && Fix.contentViews(in: win).last?.textView.string == "After and more"
        #expect(streamOK)
      }
      let sBuilder = MessageTextStreamBuilder(palette: MessageTextPalette(Fix.style))
      let history = "# Heading\n\n> Quoted\n\n```sh\necho example\n```\n\n"
      let firstDoc = sBuilder.document(parseMD(history + "Open"))
      let streamView = MessageTextContentView(document: firstDoc, isStreaming: true)
      func check(_ width: CGFloat, _ next: MessageTextDocument, from start: Int) {
        #expect(
          streamView.measurement(for: width)
            == MessageTextContentView(document: next).measurement(for: width)
            && streamView.fragmentFit.measuredFrom == start)
      }
      check(240, firstDoc, from: 0)
      let wrapDoc = sBuilder.document(parseMD(history + rep("Open line ", 30)))
      streamView.show(wrapDoc, isStreaming: true)
      check(240, wrapDoc, from: firstDoc.tailStart)
      check(480, wrapDoc, from: 0)
      let editedDoc = sBuilder.document(parseMD("A replacement 🙂\n\nNew tail"))
      streamView.show(editedDoc, isStreaming: true, continuesStream: false)
      check(480, editedDoc, from: 0)
    }
    @Test func closedPrefixAndViewPoolReuse() throws {
      let (origin, keyAttr) = (
        MessageTextClosedPrefix.Origin(), NSAttributedString.Key("link-target")
      )
      let origAttr = NSMutableAttributedString(string: "One\nOpen this\nTail")
      origAttr.addAttribute(keyAttr, value: "https://example.org/old", range: rng(9, 4))
      let updAttr = NSMutableAttributedString(attributedString: origAttr)
      updAttr.addAttribute(keyAttr, value: "https://example.org/new", range: rng(9, 4))
      let pref = MessageTextClosedPrefix(length: 14, origin: nil)
      let poolDoc = Fix.document(rep("Words wrap across. ", 12))
      let (hostA, hostB) = (MessageTextHostView(), MessageTextHostView())
      hostA.show(poolDoc, fillsWidth: true) { _ in }
      let (madeBefore, content) = (MessageTextViews.shared.made, try req(hostA.content))
      _ = hostA.fittingSize(for: 500)
      hostA.releaseContent()
      hostB.show(poolDoc, fillsWidth: true) { _ in }
      _ = hostB.fittingSize(for: 500)
      defer { hostB.releaseContent() }
      var darkBuilder = MessageTextBuilder(
        palette: MessageTextPalette(
          MessageTextStyle(
            environment: NativeViewContext().setting(\.colorScheme, .dark), code: MessageCodeFont())
        ))
      let pool = MessageTextViews(limit: 8)
      pool.checkIn(pool.checkOut(Fix.document("Words")))
      let idleBefore = pool.idleCount
      _ = pool.checkOut(darkBuilder.document(parseMD("Words")))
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
      let longCode = "```swift\nlet a = \"\(rep("longIdentifier ", 30))\"\nlet b = 2\n```"
      try await withTranscript(width: 500, height: 600) {
        MessageMarkdown(text: longCode).makeView(in: $0)
      } run: { win in
        let codeView = try req(Fix.contentViews(in: win).first)
        let header = try codeView.firstSubview(MessageCodeHeaderView.self)
        let (wrappedH, initWrap) = (
          codeView.frame.height, header.wrapsLines && codeView.overflows.isEmpty
        )
        _ = (try win.click(header.wrapButton), win.settle())
        let overflow = try req(codeView.overflows.values.first)
        let overOK =
          !header.wrapsLines && overflow.contentWidth > overflow.bounds.width
          && overflow.textView.string.contains("let b = 2")
        let (spy, prevResp) = (ScrollSpy(), unsafe overflow.nextResponder)
        unsafe overflow.nextResponder = spy
        defer { unsafe overflow.nextResponder = prevResp }
        func wheel(_ across: Int32, _ down: Int32) throws -> NSEvent {
          try req(
            CGEvent(
              scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: down,
              wheel2: across, wheel3: 0
            ).flatMap(NSEvent.init(cgEvent:)))
        }
        overflow.scrollWheel(with: try wheel(0, -40))
        overflow.scrollWheel(with: try wheel(-60, 0))
        _ = (try win.click(header.wrapButton), win.settle())
        let wrapOK =
          initWrap && overOK && spy.scrolls == 1 && header.wrapsLines && codeView.overflows.isEmpty
          && abs(codeView.frame.height - wrappedH) < 1
        #expect(wrapOK)
      }
      let addr = "https://example.com/first"
      let hosted = LinkedTextScreen({
        NativeStack(
          insets: .init(40),
          views: [MessageMarkdown(text: "Plain, then [the site](\(addr)), more.").makeView(in: $0)])
      })
      defer { hosted.screen.close() }
      let linkContent = try req(Fix.contentViews(in: hosted.screen).first)
      let link = try req(linkContent.linkRects.first)
      let center = linkContent.textView.convert(link.rect.center, to: hosted.screen.host)
      let beside = linkContent.textView.convert(
        pos(link.rect.minX - 30, link.rect.midY), to: hosted.screen.host)
      let (hitCenter, hitBeside) = try (
        hosted.openedByClicking(center), hosted.openedByClicking(beside)
      )
      NSCursor.arrow.set()
      linkContent.textView.mouseMoved(with: try hosted.moved(to: center))
      let hoverOK =
        link.url.absoluteString == addr && linkContent.textView.isSelectable
        && !linkContent.textView.isEditable && hitCenter == [addr] && hitBeside.isEmpty
        && NSCursor.current == NSCursor.pointingHand
      hosted.show { MarkdownView("plain words [the site](\(addr)) more words").makeView(in: $0) }
      let dragRect = try req(hosted.linkRects.first)
      try hosted.screen.dragSelection(
        from: pos(dragRect.minX - 20, dragRect.midY), to: pos(dragRect.maxX + 20, dragRect.midY))
      let editor = try req(hosted.screen.window.firstResponder as? NSTextView)
      let sel = Range(editor.selectedRange(), in: editor.string).map { editor.string[$0] }
      #expect(hoverOK && sel?.contains("the site") == true && hosted.opened.isEmpty)
      hosted.screen.window.setContentSize(NSSize(width: 260, height: 500))
      hosted.show {
        MarkdownView(
          "Read [a link with enough words in it to run on to a second line](\(addr)) first."
        ).makeView(in: $0)
      }
      try #require(hosted.linkRects.count >= 2)
      for rect in hosted.linkRects { #expect(try hosted.openedByClicking(rect.center) == [addr]) }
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
      let (doc, built) = (try req(ready), Fix.document(Self.sampleAnswer))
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
      _ = (queue.prioritize(["a"], at: [0]), queue.offer("b"))
      let citeDoc = Fix.document("🌿 [Notes](docs/missing.md:7) and [Web](https://example.com).")
      let citeRaster = raster(citeDoc, width: 410)
      let (area, firstLink) = (try req(citeRaster.fileAreas.first), try req(citeRaster.links.first))
      let citeView = MessageTextContentView(document: citeDoc)
      let copied = HostLog()
      citeView.copyFileCitation = { copied.add($0) }
      _ = citeView.measurement(for: 410)
      let item = try req(citeView.textView.fileMenu?(area.rect.center)?.items.first)
      let itemAction = try req(item.action)
      let drawn = raster(built)
      let liveMeasure = MessageTextContentView(document: built).measurement(for: 500)
      let one = raster(Fix.document("One line."), width: 300, scale: 1)
      let rasters = MessageTextRasters(byteLimit: one.byteCount * 2)
      let keys = (0..<3).map { MessageTextRasterKey(document: UInt64($0), width: 300, scale: 1) }
      rasters.store(one, for: keys[0])
      rasters.store(raster(Fix.document("Two."), width: 300, scale: 1), for: keys[1])
      _ = rasters.raster(for: keys[0])
      rasters.store(raster(Fix.document("Three."), width: 300, scale: 1), for: keys[2])
      let rView = MessageTextRasterView(document: built, raster: drawn)
      rView.frame = CGRect(x: 0, y: 0, width: 500, height: drawn.size.height)
      _ = (rView.layoutSubtreeIfNeeded(), rView.releaseBitmap())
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
          && NSApplication.shared.sendAction(itemAction, to: item.target, from: item)
          && copied.entries == ["docs/missing.md:7"]
          && citeView.fileMenu(at: firstLink.rect.center) == nil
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
    private func makeTempDir() throws -> URL {
      let dir = tempURL("md-\(UUID())")
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      return dir
    }
    @Test func codeBlockStreamingAndDownload() async throws {
      try await withScratchDefaults("code-wrap") { defs in
        defs.set(true, forKey: codeBlockWordWrapKey)
        let ctx = NativeViewContext().setting(\.settingsDefaults, defs)
        let output = (["🐈\t" + rep("long line ", 45)] + (1...72).map { "line \($0)" }).joined(
          separator: "\n")
        func codeBlock(_ code: String) -> CodeBlockView {
          CodeBlockView(code: code, language: nil, maxLines: 30)
        }
        func swiftBlock(_ code: String) -> MarkdownBlockView {
          MarkdownBlockView(block: .code(language: "swift", code: code))
        }
        let codeView = codeBlock(output).makeView(in: ctx)
        try await withSlot(NativeStack(views: [codeView]), width: 280, height: 700) { win in
          @MainActor func updateCode(_ code: String) {
            _ = (codeBlock(code).update(codeView, in: ctx), win.settle())
          }
          let panel = try win.first(MacCodeBlock.Panel.self)
          let header = try panel.firstSubview(MessageCodeHeaderView.self)
          let (text, vis) = (panel.textView, panel.scroll.contentView)
          let initOK =
            text.string == output && text.isSelectable && !text.isEditable
            && panel.frame.height < text.frame.height
            && abs(text.frame.width - vis.bounds.width) < 1
          try win.click(header.wrapButton)
          let unwrappedOK =
            !defs.bool(forKey: codeBlockWordWrapKey) && text.frame.width > 2 * vis.bounds.width
          vis.scroll(to: pos(120, 90))
          let scrolledOK = vis.bounds.minX > 0 && vis.bounds.minY > 0
          let (sel, updated) = (rng(0, 2), output + "\u{301}\ncomplete")
          try win.click(header.wrapButton)
          _ = (text.setSelectedRange(sel), updateCode(updated), text.copy(nil))
          let wrappedOK =
            vis.bounds.minX == 0 && header.wrapsLines && win.allViews.contains(panel)
            && text.string == updated && text.selectedRange() == sel && copiedText() == "🐈"
          try win.click(header.copyButton)
          let copiedOK =
            copiedText() == updated && header.copyButton.accessibilityLabel() == "Copied"
          updateCode("different\nresult")
          let codeBlockOK =
            initOK && unwrappedOK && scrolledOK && wrappedOK && copiedOK
            && text.selectedRange().length == 0 && text.string == "different\nresult"
          #expect(codeBlockOK)
          let openCtx = NativeViewContext().setting(\.markdownBlockIsOpen, true)
          let first = "let a = \"🛠\""
          let card = swiftBlock(first).makeView(in: openCtx)
          win.show(card)
          let cardPanel = try win.first(MacCodeBlock.Panel.self)
          let storage = try req(unsafe cardPanel.textView.textStorage)
          let emoji = NSRange(try req(first.range(of: "🛠")), in: first)
          cardPanel.textView.setSelectedRange(emoji)
          func fgCol() -> NSColor? {
            unsafe storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
          }
          let (plainCol, full) = (fgCol(), first + "\nlet b = 2")
          let reusedOpen = swiftBlock(full).makeView(in: openCtx, reusing: card) === card
          win.settle()
          let openOK =
            cardPanel.textView.string == full && cardPanel.textView.selectedRange() == emoji
            && swiftBlock(full).makeView(in: .init(), reusing: card) === card
          win.settle()
          let kwCol = fgCol()
          let highlightOK =
            reusedOpen && openOK && kwCol != nil && kwCol != plainCol
            && cardPanel.textView.selectedRange() == emoji
          #expect(highlightOK)
          try win.expectShows("Swift")
          let dir = try makeTempDir()
          defer { try? FileManager.default.removeItem(at: dir) }
          let codeURL = dir.appendingPathComponent("snippet.swift")
          _ = (SystemSideEffects.reset(), SystemSideEffects.answer(panel: .OK, panelURL: codeURL))
          let flat = NativeViewContext(view: win.host).setting(\.flattensGlass, true)
          win.show(CodeBlockView(code: "let a = 1", language: "swift").makeView(in: flat))
          try win.clickButton(id: "markdown.code.download")
          let wrote = await win.waitUntil {
            (try? String(contentsOf: codeURL, encoding: .utf8)) == "let a = 1"
          }
          let saveOK =
            wrote && SystemSideEffects.record.panelCount == 1
            && SystemSideEffects.record.alertMessages.isEmpty
          #expect(saveOK)
        }
      }
    }
    @Test func hostileInputsPromptCommandsAndCLIMarkdown() throws {
      let deepQuote = rep("> ", MarkdownParser.maxNesting + 4) + "bottom"
      var (blocks, depth) = (parseMD(deepQuote), 0)
      while case .quote(let inner)? = blocks.first { (blocks, depth) = (inner, depth + 1) }
      let hostile = [
        "",
        "\u{202E}مرحبا بالعالم שלום עולם 👩‍👩‍👧‍👦🏳️‍🌈 e\u{0301}\u{0327}\u{0323} Z\u{0334}\u{0335}\u{0336}",
        "first line\nsecond\tline\r\n\n\t\ttail\u{0}end", rep("W", 10_000), deepQuote,
        rep("*", 5_000), rep("`", 5_000), "```\nnever closed", "\\(" + rep("\\frac{", 500),
        "![](data:image/svg+xml;base64,PHN2Zz4=)", "<script>alert(1)</script>", "\u{0}\u{1}\u{2}",
      ]
      try withSlot(width: 420, height: 700) { win in
        for src in hostile { win.show(NativeScrollPane(content: MarkdownView(src).makeView())) }
        let ctx = NativeViewContext(view: win.host).setting(\.flattensGlass, true)
        win.show(
          CLIStyledMarkdown(
            text:
              "# Title\n\nfirst line\nsecond line\n\n- [x] done\n- [ ] open\n\n> quoted\n> more\n\n```swift\nlet answer = 42\n```\n\n![a chart](./chart.png)\n\n$$x^2$$"
          ).makeView(in: ctx))
        try win.expectShows(
          "# Title", "first line", "second line", "\u{2611}", "\u{2610}", "quoted", "more",
          "let answer", "[Image: a chart]", "x\u{00B2}")
        win.show(
          CLIStyledMarkdown(text: "```swift\nlet answer = 42\n```", isStreaming: true).makeView(
            in: ctx))
        try win.expectShows("let answer")
      }
      let cmds = [
        SlashCommand(name: "review"), SlashCommand(name: "lint", prefix: "$", isSkill: true),
      ]
      let cmdPara = try firstPara(PromptCommand.marked("/review it", commands: cmds))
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
          && ["/unknown thing", "please /review", "/reviewer"].allSatisfy {
            PromptCommand.marked($0, commands: cmds) == $0
          }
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
      func mathReq(_ src: String, display: Bool = true, size: CGFloat = 15) -> RichBlockRequest {
        .init(kind: .math(display: display, size: size), source: src)
      }
      let display = mathReq("x = \\frac{-b \\pm \\sqrt{b^2-4ac}}{2a}")
      let (badTex, cachedDiag, reqOne) = ("\\frac{1}{", "graph LR; A-->|Done|B", mathReq("x"))
      let typeset = try await renderer.render(display)
      let inline = try await renderer.render(mathReq("x_i^2", display: false))
      let flow = try await renderer.render(
        .init(
          kind: .mermaid(dark: false),
          source: "graph TD\n  A[Start] --> B{Ready?}\n  B -->|Yes| C[Ship]\n  B -->|No| D[Fix]"))
      await #expect(throws: RichBlockError.self) { try await renderer.render(mathReq(badTex)) }
      do {
        _ = try await renderer.render(.init(kind: .mermaid(dark: true), source: "graph TD\nA -->"))
        Issue.record("broken diagram rendered")
      } catch let RichBlockError.invalidSource(msg) { #expect(!msg.isEmpty) }
      _ = try await renderer.render(reqOne)
      renderer.webViewWebContentProcessDidTerminate(WKWebView())
      let recovered = try await renderer.render(reqOne)
      func packed(_ bytes: [UInt8]) throws -> Data {
        // swiftlint:disable:next legacy_objc_type
        try (Data(bytes) as NSData).compressed(using: .lzma) as Data
      }
      let unpacked = try RichBlockRenderer.unpackMermaid(try packed(Array("graph".utf8)))
      #expect(throws: (any Error).self) { try RichBlockRenderer.unpackMermaid(Data([1, 2, 3])) }
      #expect(throws: RichBlockError.unavailable("diagram")) {
        try RichBlockRenderer.unpackMermaid(try packed([0xFF, 0xFE]))
      }
      let emptyDir = try makeTempDir()
      defer { try? FileManager.default.removeItem(at: emptyDir) }
      let missing = RichBlockRenderer(resources: try req(Bundle(url: emptyDir)))
      await #expect(throws: RichBlockError.unavailable("math and diagram")) {
        try await missing.render(reqOne)
      }
      #expect(
        typeset.size.width > 100 && typeset.size.height > 30 && renderer.cached(display) != nil
          && typeset.image.width >= Int(typeset.size.width) && inline.baseline > 0
          && inline.baseline < inline.size.height && flow.size.width > 100 && flow.size.height > 100
          && recovered.size.width > 0 && unpacked == "graph" && missing.cached(reqOne) == nil)
      _ = try await renderer.render(.init(kind: .mermaid(dark: false), source: cachedDiag))
      try await withSlot(width: 700, height: 500) { win in
        let flat = NativeViewContext(view: win.host).setting(\.flattensGlass, true)
        win.show(MathBlockView(tex: "x^2").makeView(in: flat.setting(\.markdownBlockIsOpen, true)))
        try win.expectShows("x\u{00B2}")
        win.show(MathBlockView(tex: badTex).makeView(in: flat))
        await #expect(throws: RichBlockError.self) {
          try await renderer.render(mathReq(badTex, size: TypeRamp.defaultBody))
        }
        try await win.letTasksRun(passes: 20)
        try win.expectShows(MathText.unicode(badTex))
        win.show(MermaidBlockView(source: "graph TD; A-->B").makeView(in: flat))
        let showedDiag = try await win.waitUntil { try win.shows("Diagram") }
        let btns = { win.controlFrames(including: { $0 is NSButton }) }
        let cnt4 = btns().count == 4
        try win.click(btns()[2].center)
        let copiedDiag = copiedText() == "graph TD; A-->B"
        try win.click(btns()[0].center)
        try win.expectShows("graph TD; A-->B", "Show Diagram")
        try win.click(btns()[btns().count - 1].center)
        try win.expectShows(hidden: ["Show Diagram"])
        try win.click(btns()[1].center)
        let hadSheet = win.window.attachedSheet != nil
        if let sheet = win.window.attachedSheet { win.window.endSheet(sheet) }
        win.settle()
        win.show(MermaidBlockView(source: "graph TD; A--").makeView(in: flat))
        let showedErr = try await win.waitUntil {
          try win.shows("Mermaid couldn\u{2019}t render this diagram")
        }
        try win.expectShows("graph TD; A--")
        win.show(
          MermaidBlockView(source: cachedDiag).makeView(
            in: flat.setting(\.colorScheme, .light).setting(\.markdownBlockIsOpen, true)))
        try await letTasksRun(win)
        try win.expectShows(cachedDiag, hidden: ["Diagram"])
        #expect(showedDiag && cnt4 && copiedDiag && hadSheet && showedErr)
      }
    }
    @Test func citedFilesLoadedImageAndCaches() async throws {
      var (listed, opened, reads, imgOpened):
        ([String], [WorkspaceFileTarget], [String], [String]) = ([], [], [], [])
      let owner = EditedValue(false)
      let fileLinks = WorkspaceFileLinks(
        root: { "/home/u/ws" }, home: { "/home/u" },
        listFolder: { path in also({ listed.append(path) }, folder(["a.ts"])) },
        open: { opened.append($0) })
      let imgLinks = WorkspaceFileLinks(
        root: { "/main" }, home: { "/home" }, canBrowseHost: { owner.value },
        listFolder: { _ in folder() },
        readImage: { path in also({ reads.append("workspace \(path)") }, Data([1])) },
        readFamilyImage: { path in also({ reads.append("family \(path)") }, Data([2])) },
        open: { imgOpened.append($0.path) })
      let badImagesOK =
        imgLinks.imageTarget("./chart.PNG") == WorkspaceFileTarget(path: "chart.PNG")
        && ["../chart.png", "/worker/chart.png", "diagram.svg", "notes.md"].allSatisfy {
          imgLinks.imageTarget($0) == nil
        }
      owner.value = true
      let target = try req(imgLinks.imageTarget("/worker/chart.png"))
      imgLinks.open(target)
      owner.value = false
      imgLinks.open(target)
      let mainImg = try await imgLinks.image(at: "/main/chart.png")
      let workerImg = try await imgLinks.image(at: "/worker/chart.png")
      await #expect(throws: WorkspaceImageError.self) {
        try await imgLinks.image(at: "/worker/../chart.png")
      }
      let pixel = try req(
        Data(
          base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
        ))
      var resume: CheckedContinuation<Data, Never>?
      defer { resume?.resume(returning: pixel) }
      func makeImg(_ id: String) -> LoadedImageView {
        LoadedImageView(
          id: id, alt: id,
          load: { id == "pending" ? await withCheckedContinuation { resume = $0 } : pixel },
          unavailable: { contentLabel($0, font: .systemFont(ofSize: 14)) })
      }
      let root = makeImg("first").makeView(in: .init())
      try await withSlot(
        MarkdownView("[src/a.ts](src/a.ts)").makeView(
          in: NativeViewContext().setting(\.workspaceFileLinks, fileLinks)), width: 320, height: 160
      ) { win in
        try await letTasksRun(win)
        try win.click(pos(12, 10))
        win.show(root)
        let ready = { (try? win.button("chat-image-preview", visibleOnly: true)) != nil }
        let ready1 = await win.waitUntil(ready)
        try win.clickButton(id: "chat-image-preview", visibleOnly: true)
        let firstTitle = win.window.attachedSheet?.title
        let reusedPending = makeImg("pending").makeView(in: .init(), reusing: root) === root
        let cleared = await win.waitUntil { resume != nil && win.window.attachedSheet == nil }
        let reusedLatest = makeImg("latest").makeView(in: .init(), reusing: root) === root
        let ready2 = await win.waitUntil(ready)
        resume?.resume(returning: Data())
        resume = nil
        try await letTasksRun(win)
        try win.clickButton(id: "chat-image-preview", visibleOnly: true)
        #expect(
          listed == ["src"] && opened == [WorkspaceFileTarget(path: "src/a.ts")] && badImagesOK
            && imgOpened == ["/worker/chart.png"] && mainImg == Data([1]) && workerImg == Data([2])
            && reads == ["workspace chart.png", "family /worker/chart.png"] && ready1
            && firstTitle == "first" && reusedPending && cleared && reusedLatest && ready2
            && win.window.attachedSheet?.title == "latest")
      }
      let (cache, scoped) = (ScopedImageCache(maxImages: 2, maxBytes: 32), ScopedImageCache())
      let (started, release) = (AsyncGate(), AsyncGate())
      let page = cache.retain(["viewer"])
      var cacheReads: [String] = []
      for name in ["first", "second", "first", "third", "first", "second"] {
        _ = try await cache.image(name, on: page) {
          also({ cacheReads.append(name) }, Data(repeating: 1, count: 2))
        }
      }
      cache.release(page)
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
          source: nil, blocks: parseMD("Select this.\n\n" + tail), linked: [],
          code: MessageCodeFont(), fillsWidth: true, isStreaming: true, lastBlockIsOpen: true)
      }
      let view = block("Next").makeView(in: .init())
      let initial = view.contentSizeThatFits(width: 180)
      let text = try req(view.control.subviews.compactMap { $0 as? MessageTextSelectionView }.first)
      text.selectedRange = rng(0, 6)
      view.apply(block(rep("More words ", 20)), in: .init())
      let grewOK =
        view.contentSizeThatFits(width: 180).height > initial.height && text.copiedText == "Select"
      view.control.releaseContent()
      #expect(grewOK && text.text.isEmpty && view.control.fittingSize(for: 180) == nil)
    }
  }
#endif
