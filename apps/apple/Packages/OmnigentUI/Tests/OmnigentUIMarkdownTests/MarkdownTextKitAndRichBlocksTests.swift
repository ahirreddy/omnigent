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
  import WebKit
#elseif os(iOS)
  import UIKit
#endif
#if os(macOS)
  private typealias Fix = MessageTextFixture
  private typealias MTView = MessageTextContentView
  private typealias MTDoc = MessageTextDocument
  private typealias MTBld = MessageTextBuilder
  extension NSFont {
    func has(_ trait: NSFontDescriptor.SymbolicTraits) -> Bool {
      fontDescriptor.symbolicTraits.contains(trait)
    }
  }
  extension OffscreenWindow {
    func dragSelection(from start: CGPoint, to end: CGPoint) throws {
      func evt(_ type: NSEvent.EventType, _ pnt: CGPoint, _ delay: TimeInterval) throws -> NSEvent {
        try mouseEvent(type, location: host.convert(pnt, to: nil), delay: delay)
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
      _ = (RunLoop.main.add(post, forMode: .common), window.makeKey())
      _ = (send(try evt(.leftMouseDown, start, 0)), post.invalidate())
      _ = (NSApp.discardEvents(matching: [.leftMouseDragged, .leftMouseUp], before: nil), settle())
    }
  }
  @MainActor func copyText(_ str: NSAttributedString) -> String {
    str.messageCopyText(in: rng(0, str.length))
  }
  @MainActor func axLinks(in fld: NSTextField) -> [any NSAccessibilityProtocol] {
    fld.cell?.accessibilityChildren()?.compactMap { $0 as? any NSAccessibilityProtocol } ?? []
  }
  @MainActor func axRect(_ obj: any NSAccessibilityProtocol, in win: NSWindow, to view: NSView)
    -> CGRect
  { view.convert(win.convertFromScreen(obj.accessibilityFrame()), from: nil) }
  @MainActor final class LinkedTextScreen {
    let screen: Win
    private let slot = ViewSlot(NSView())
    private let log = HostLog()
    var opened: [String] { log.entries }
    init(_ makeView: @MainActor (Ctx) -> NSView, width: CGFloat = 700) {
      screen = Win(slot, width: width, height: 500)
      show(makeView)
    }
    func show(_ makeView: @MainActor (Ctx) -> NSView) {
      var env = Ctx(view: screen.host)
      (env.flattensGlass, env.openURL) = (true, { [log] in log.add($0.absoluteString) })
      _ = (slot.show(makeView(env), on: screen), screen.window.makeKey(), NSCursor.arrow.set())
    }
    var linkRects: [CGRect] {
      Fix.contentViews(in: screen).flatMap { view in
        view.linkRects.map { view.textView.convert($0.rect, to: screen.host) }
      }
    }
    func openedByClicking(_ pnt: CGPoint) throws -> [String] {
      _ = (log.clear(), screen.focus(nil), try screen.click(pnt), screen.settle())
      return opened
    }
  }
  @MainActor @Suite("TextKit documents, streaming, prewarm & raster", .serialized)
  struct MessageTextDocumentAndRuntimeTests {
    private static let sampleAnswer =
      "## Step 3\n\nA paragraph with `code` and [a link](https://example.com/a).\n\n```swift\nlet a = 1\n```"
    private var rasterStyle: MessageTextRasterStyle {
      let pal = Fix.palette
      return .init(
        codeSurface: pal.codeSurface.cgColor, codeHeader: pal.hover.cgColor,
        separator: pal.separator.cgColor, border: pal.border.cgColor,
        quoteBar: pal.tertiary.cgColor, link: pal.link.cgColor, codeRadius: 16)
    }
    private func raster(_ doc: MTDoc, width: CGFloat = 500, scale: CGFloat = 2) -> MessageTextRaster
    { MessageTextRaster.make(doc.run, width: width, scale: scale, style: rasterStyle) }
    @Test func documentFormattingSplitCacheAndInlineMath() throws {
      let doc = Fix.document(
        "# Title\n\nSome **bold**, *slanted*, `code` and [a link](https://example.com/a).")
      let (txt, url) = (doc.text, try exURL("a"))
      let listDoc = Fix.document("- one\n  - nested\n\n3. three\n\n> quoted").text
      let codeDoc = Fix.document("Before\n\n```swift\nlet a = 1\n\nlet b = 2\n```")
      let off = Fix.offset(of: "let a", in: codeDoc.text)
      func fgCol(_ idx: Int) -> NSColor? {
        Fix.value(.foregroundColor, at: idx, in: codeDoc.text, as: NSColor.self)
      }
      let tblDoc = Fix.document("| Step | Owner |\n| --- | ---: |\n| 1 | `team-a` |").text
      let splitMd = "First.\n\n$$\nx^2\n$$\n\nSecond.\n\n```mermaid\ngraph TD\n  A --> B\n```"
      let kinds = MessageTextSplit(parseMD(splitMd), ramp: Fix.ramp).pieces.map {
        switch $0.content {
        case .text(let blocks): "text \(blocks.count)"
        case .block(.math): "math"
        case .block(.code(let lang, _)): "code \(lang ?? "")"
        case .block: "other"
        }
      }
      let cache = MessageTextDocuments(limit: 2)
      func key(_ text: String) -> MessageTextDocumentKey {
        .init(text: text, piece: 0, style: Fix.style, linked: [])
      }
      var built = 0
      let orig = cache.document(for: key("Visible")) {
        also({ built += 1 }, Fix.document("Visible"))
      }
      _ = (
        cache.prepare(for: key("Distant")) { Fix.document("Distant") },
        cache.prepare(for: key("Visible"), forDisplay: true) { orig },
        cache.prepare(for: key("New")) { Fix.document("New") }
      )
      let cgCtx = try req(
        unsafe CGContext(
          data: nil, width: 40, height: 36, bitsPerComponent: 8, bytesPerRow: 0,
          space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      var mathBuilder = MTBld(palette: Fix.palette)
      mathBuilder.typesetMath = [
        "x^2": RenderedRichBlock(
          image: try req(cgCtx.makeImage()), scale: 2, size: dim(20, 18), baseline: 14)
      ]
      let mathText = mathBuilder.document(parseMD("Area \\(x^2\\) here.")).text
      let spot = Fix.offset(of: "\u{FFFC}", in: mathText)
      let mark = Fix.value(.messageMath, at: spot, in: mathText, as: MessageMathMark.self)
      chk(
        txt.string == "Title\nSome bold, slanted, code and a link.",
        Fix.font(at: 0, in: txt)?.pointSize == Fix.ramp.heading(1),
        Fix.font(at: "slanted", in: txt)?.has(.italic) == true,
        Fix.font(at: "code", in: txt)?.has(.monoSpace) == true,
        Fix.value(.link, at: "a link", in: txt, as: URL.self) == url,
        listDoc.string == "\t•\tone\n\t•\tnested\n\t3.\tthree\nquoted",
        Fix.value(
          .messageQuotes, at: Fix.offset(of: "quoted", in: listDoc), in: listDoc,
          as: MessageQuoteMarks.self)?.bars.count == 1, codeDoc.hasWideBlocks,
        fgCol(off) != fgCol(off + 4), copyText(tblDoc) == "Step\tOwner\n1\tteam-a",
        copyText(codeDoc.text) == "Before\nlet a = 1\n\nlet b = 2",
        kinds == ["text 1", "math", "text 1", "code mermaid"], built == 1,
        cache.cached(key("Visible")) === orig, cache.cached(key("Distant")) == nil,
        !Fix.style.hasSameLook(as: Fix.style(ctx(\.legibilityWeight, .bold))), spot == 5,
        mark?.baseline == 14, copyText(mathText) == "Area x² here.")
    }
    @Observable fileprivate final class Streamed {
      var text: String
      var isStreaming = true
      init(_ text: String) { self.text = text }
    }
    @Test func streamingPrefixPoolAndPrewarm() async throws {
      func host(_ answer: Streamed) -> NSView {
        ObservedSlot {
          MarkdownView(answer.text, isStreaming: answer.isStreaming)
        } apply: { inp, slot in
          slot.mount({ inp.makeView(in: .init()) }, { inp.update($0, in: .init()) })
        }
      }
      func color(_ word: String, in view: MTView) throws -> NSColor? {
        Fix.value(
          .foregroundColor, at: word,
          in: try req(view.textView.textContentStorage?.attributedString), as: NSColor.self)
      }
      let answer = Streamed("First paragraph")
      try await withSlot(host(answer), width: 520, height: 700) { win in
        @MainActor func set(_ text: String, streaming: Bool = true) async {
          (answer.text, answer.isStreaming) = (text, streaming)
          await win.settleTasks()
        }
        let view = try req(Fix.contentViews(in: win).first)
        let initH = view.frame.height
        await set(
          "First paragraph.\n\nSecond: " + rep("more words ", 20) + "\n\n```swift\nlet a = 1")
        let (grewOK, openSame) = try (
          Fix.contentViews(in: win).first === view && view.frame.height > initH,
          color("let", in: view) == color("a = 1", in: view)
        )
        await set(answer.text + "\n```", streaming: false)
        chk(
          grewOK, openSame, try color("let", in: view) != color("a = 1", in: view),
          !view.isStreaming, view.subviews.contains { $0 is MessageCodeHeaderView })
      }
      let origin = MessageTextClosedPrefix.Origin()
      let pref = MessageTextClosedPrefix(length: 14, origin: nil)
      let poolDoc = Fix.document(rep("Words wrap across. ", 12))
      let (hostA, hostB) = (MessageTextHostView(), MessageTextHostView())
      hostA.show(poolDoc, fillsWidth: true) { _ in }
      let (madeBefore, content) = (MessageTextViews.shared.made, try req(hostA.content))
      _ = (hostA.fittingSize(for: 500), hostA.releaseContent())
      _ = (hostB.show(poolDoc, fillsWidth: true) { _ in }, hostB.fittingSize(for: 500))
      defer { hostB.releaseContent() }
      let docs = MessageTextDocuments(limit: 8)
      let prewarm = MessageTextPrewarm(limit: 8, documents: docs)
      _ = (prewarm.offer(Self.sampleAnswer), prewarm.note(palette: Fix.palette, width: 500))
      let key = MessageTextDocumentKey(
        text: Self.sampleAnswer, piece: 0, style: Fix.style, linked: [])
      var ready: MTDoc?
      for _ in 0..<400 where ready == nil {
        ready = docs.cached(key)
        if ready == nil { try await Task.sleep(for: .milliseconds(10)) }
      }
      let (doc, built) = (try req(ready), Fix.document(Self.sampleAnswer))
      let citeDoc = Fix.document("🌿 [Notes](docs/missing.md:7) and [Web](https://example.com).")
      let citeRaster = raster(citeDoc, width: 410)
      let area = try req(citeRaster.fileAreas.first)
      let (citeView, copied) = (MTView(document: citeDoc), HostLog())
      citeView.copyFileCitation = { copied.add($0) }
      _ = citeView.measurement(for: 410)
      let item = try req(citeView.textView.fileMenu?(area.rect.center)?.items.first)
      let drawn = raster(built)
      let rView = MessageTextRasterView(document: built, raster: drawn)
      rView.frame = box(0, 0, 500, drawn.size.height)
      _ = (rView.layoutSubtreeIfNeeded(), rView.releaseBitmap())
      let wasReleased = rView.isReleased
      _ = (rView.show(drawn), rView.activate())
      let wasLive = !rView.isReleased && rView.live != nil
      rView.deactivate()
      chk(
        MessageTextClosedPrefix(length: 3, origin: origin).unchangedLength(
          from: NSAttributedString(string: "🙂\nOne"),
          to: NSAttributedString(string: "🙂\nOne grows"), with: .init(length: 6, origin: origin),
          upTo: 8) == 3,
        pref.unchangedLength(
          from: NSAttributedString(string: "One\nOpen this\nTail"),
          to: NSAttributedString(string: "One\nOpen this\nTail"), with: pref, upTo: .max) == 14,
        hostB.content === content, MessageTextViews.shared.made == madeBefore,
        doc.text.string == built.text.string, area.path == "docs/missing.md:7",
        NSApplication.shared.sendAction(try req(item.action), to: item.target, from: item),
        copied.entries == ["docs/missing.md:7"], wasReleased, wasLive, rView.live == nil)
    }
    @Test func codeWrapOverflowLinksAndDownload() async throws {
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
        _ = (try win.click(header.wrapButton), win.settle())
        let overflow = try req(codeView.overflows.values.first)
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
        chk(
          overflow.contentWidth > overflow.bounds.width, spy.scrolls == 1, header.wrapsLines,
          codeView.overflows.isEmpty)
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
      hosted.show { MarkdownView("plain words [the site](\(addr)) more words").makeView(in: $0) }
      let dragRect = try req(hosted.linkRects.first)
      try hosted.screen.dragSelection(
        from: pos(dragRect.minX - 20, dragRect.midY), to: pos(dragRect.maxX + 20, dragRect.midY))
      let editor = try req(hosted.screen.responder as? NSTextView)
      let sel = Range(editor.selectedRange(), in: editor.string).map { editor.string[$0] }
      let dir = tempURL("md-\(UUID())")
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: dir) }
      let codeURL = dir.appendingPathComponent("snippet.swift")
      _ = (Side.reset(), Side.answer(panel: .OK, panelURL: codeURL))
      try await withSlot(
        CodeBlockView(code: "let a = 1", language: "swift").makeView(
          in: ctx(\.flattensGlass, true)), width: 280, height: 240
      ) { win in
        let header = try win.first(MessageCodeHeaderView.self)
        try win.click(header.copyButton)
        let copied = copiedText() == "let a = 1" && header.copyButton.axLbl == "Copied"
        try win.clickButton(id: "markdown.code.download")
        let wrote = await win.waitUntil {
          (try? String(contentsOf: codeURL, encoding: .utf8)) == "let a = 1"
        }
        chk(
          hitCenter == [addr], hitBeside.isEmpty, sel?.contains("the site") == true,
          hosted.opened.isEmpty, copied, wrote)
      }
    }
  }
  @MainActor
  @Suite(
    "Rich blocks, hostile inputs, images & caches", .serialized, .timeLimit(.minutes(1)))
  struct MarkdownBlocksAndRichRenderTests {
    private let renderer = RichBlockRenderer.shared
    @Test func hostileInputsPromptCommandsAndCLIMarkdown() throws {
      let deepQuote = rep("> ", MarkdownParser.maxNesting + 4) + "bottom"
      var (blocks, depth) = (parseMD(deepQuote), 0)
      while case .quote(let inner)? = blocks.first { (blocks, depth) = (inner, depth + 1) }
      try withSlot(width: 420, height: 700) { win in
        for src in [
          "", "\u{202E}مرحبا 👩‍👩‍👧‍👦 e\u{0301}", rep("W", 2_000), deepQuote,
          "```\nnever closed", "\\(" + rep("\\frac{", 100), "<script>alert(1)</script>",
        ] { win.show(NativeScrollPane(content: MarkdownView(src).makeView())) }
        let env = Ctx(view: win.host).setting(\.flattensGlass, true)
        win.show(
          CLIStyledMarkdown(
            text: "# Title\n\n- [x] done\n> quoted\n\n```swift\nlet answer = 42\n```\n\n$$x^2$$"
          ).makeView(in: env))
        try win.expectShows("# Title", "\u{2611}", "quoted", "let answer", "x\u{00B2}")
      }
      let cmds = [
        SlashCommand(name: "review"), SlashCommand(name: "lint", prefix: "$", isSkill: true),
      ]
      let cmdDoc = Fix.document(PromptCommand.marked("/review the store", commands: cmds))
      chk(
        depth == MarkdownParser.maxNesting,
        PromptCommand.marked("/unknown thing", commands: cmds) == "/unknown thing",
        PromptCommand.marked("/review the store", commands: cmds)
          == "[/review](omnigent-command:) the store",
        PromptCommand.marked("$lint src", commands: cmds) == "[$lint](omnigent-command:) src",
        Fix.value(.foregroundColor, at: 1, in: cmdDoc.text, as: NSColor.self) == Fix.palette.accent)
    }
    @Test func richBlockRenderingFallbacksAndRecovery() async throws {
      func mathReq(_ src: String, display: Bool = true) -> RichBlockRequest {
        .init(kind: .math(display: display, size: 15), source: src)
      }
      let (badTex, cachedDiag, reqOne) = ("\\frac{1}{", "graph LR; A-->|Done|B", mathReq("x"))
      let typeset = try await renderer.render(mathReq("x = \\frac{-b \\pm \\sqrt{b^2-4ac}}{2a}"))
      let inline = try await renderer.render(mathReq("x_i^2", display: false))
      let flow = try await renderer.render(
        .init(kind: .mermaid(dark: false), source: "graph TD\n  A[Start] --> B[Ship]"))
      await #expect(throws: RichBlockError.self) { try await renderer.render(mathReq(badTex)) }
      await #expect(throws: RichBlockError.self) {
        try await renderer.render(.init(kind: .mermaid(dark: true), source: "graph TD\nA -->"))
      }
      _ = try await renderer.render(reqOne)
      renderer.webViewWebContentProcessDidTerminate(WKWebView())
      let recovered = try await renderer.render(reqOne)
      func packed(_ bytes: [UInt8]) throws -> Data {
        // swiftlint:disable:next legacy_objc_type
        try (Data(bytes) as NSData).compressed(using: .lzma) as Data
      }
      let unpacked = try RichBlockRenderer.unpackMermaid(try packed(Array("graph".utf8)))
      #expect(throws: (any Error).self) { try RichBlockRenderer.unpackMermaid(Data([1, 2, 3])) }
      let emptyDir = tempURL("md-\(UUID())")
      try FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: emptyDir) }
      let missing = RichBlockRenderer(resources: try req(Bundle(url: emptyDir)))
      await #expect(throws: RichBlockError.unavailable("math and diagram")) {
        try await missing.render(reqOne)
      }
      chk(
        typeset.size.width > 100, inline.baseline > 0 && inline.baseline < inline.size.height,
        flow.size.width > 100, recovered.size.width > 0, unpacked == "graph")
      _ = try await renderer.render(.init(kind: .mermaid(dark: false), source: cachedDiag))
      try await withSlot(width: 700, height: 500) { win in
        let flat = Ctx(view: win.host).setting(\.flattensGlass, true)
        let btns = { win.controlFrames(including: { $0 is NSButton }) }
        try await win.drive(
          .show(MathBlockView(tex: "x^2").makeView(in: flat.setting(\.markdownBlockIsOpen, true))),
          .has("x\u{00B2}"),
          .show(MermaidBlockView(source: "graph TD; A-->B").makeView(in: flat)), .sees("Diagram"),
          .act { try $0.click(btns()[2].center) }, .exp(copiedText() == "graph TD; A-->B"),
          .act { try $0.click(btns()[0].center) }, .has("graph TD; A-->B", "Show Diagram"),
          .act { try $0.click(btns()[1].center) }, .exp(win.sheet != nil), .endSht, .tick,
          .show(MermaidBlockView(source: "graph TD; A--").makeView(in: flat)),
          .sees("Mermaid couldn\u{2019}t render this diagram"),
          .show(
            MermaidBlockView(source: cachedDiag).makeView(
              in: flat.setting(\.colorScheme, .light).setting(\.markdownBlockIsOpen, true))),
          .run(), .see([cachedDiag], hidden: ["Diagram"]))
      }
    }
    @Test func imagesLoadedImageAndCaches() async throws {
      var (reads, imgOpened): ([String], [String]) = ([], [])
      let owner = Val(false)
      let imgLinks = WorkspaceFileLinks(
        root: { "/main" }, home: { "/home" }, canBrowseHost: { owner.value },
        listFolder: { _ in folder() },
        readImage: { path in also({ reads.append("workspace \(path)") }, Data([1])) },
        readFamilyImage: { path in also({ reads.append("family \(path)") }, Data([2])) },
        open: { imgOpened.append($0.path) })
      let badImagesOK =
        imgLinks.imageTarget("./chart.PNG") == WorkspaceFileTarget(path: "chart.PNG")
        && ["../chart.png", "/worker/chart.png", "diagram.svg"].allSatisfy {
          imgLinks.imageTarget($0) == nil
        }
      owner.value = true
      let target = try req(imgLinks.imageTarget("/worker/chart.png"))
      imgLinks.open(target)
      let (mainImg, workerImg) = try await (
        imgLinks.image(at: "/main/chart.png"), imgLinks.image(at: "/worker/chart.png")
      )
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
        .init(
          id: id, alt: id,
          load: { id == "pending" ? await withCheckedContinuation { resume = $0 } : pixel },
          unavailable: { contentLabel($0, font: .systemFont(ofSize: 14)) })
      }
      let root = makeImg("first").makeView(in: .init())
      try await withSlot(root, width: 320, height: 160) { win in
        let ready = { (try? win.button("chat-image-preview", visibleOnly: true)) != nil }
        try await win.drive(.til(ready()), .vis("chat-image-preview"))
        let firstTitle = win.sheet?.title
        let reusedPending = makeImg("pending").makeView(in: .init(), reusing: root) === root
        let cleared = await win.waitUntil { resume != nil && win.sheet == nil }
        let reusedLatest = makeImg("latest").makeView(in: .init(), reusing: root) === root
        let ready2 = await win.waitUntil(ready)
        resume?.resume(returning: Data())
        resume = nil
        try await win.drive(.run(), .vis("chat-image-preview"))
        chk(
          badImagesOK, imgOpened == ["/worker/chart.png"], mainImg == Data([1]),
          workerImg == Data([2]), reads == ["workspace chart.png", "family /worker/chart.png"],
          firstTitle == "first", reusedPending, cleared, reusedLatest, ready2,
          win.sheet?.title == "latest")
      }
      let (cache, scoped) = (ScopedImageCache(maxImages: 2, maxBytes: 32), ScopedImageCache())
      let (started, release, page) = (AsyncGate(), AsyncGate(), cache.retain(["viewer"]))
      var cacheReads: [String] = []
      for name in ["first", "second", "first", "third", "second"] {
        _ = try await cache.image(name, on: page) {
          also({ cacheReads.append(name) }, Data(repeating: 1, count: 2))
        }
      }
      cache.release(page)
      let oldPage = scoped.retain(["viewer"])
      let stale = Task {
        try await scoped.image("asset", on: oldPage) {
          _ = (started.open(), await release.wait())
          return Data([1])
        }
      }
      _ = (await started.wait(), scoped.release(oldPage))
      let nextPage = scoped.retain(["viewer"])
      release.open()
      await #expect(throws: CancellationError.self) { try await stale.value }
      chk(
        cacheReads == ["first", "second", "third", "second"],
        try await scoped.image("asset", on: nextPage) { Data([2]) } == Data([2]))
      scoped.release(nextPage)
    }
  }
#elseif os(iOS)
  @MainActor @Suite("A live UIKit Markdown run") struct MobileMessageRunTests {
    @Test func selectedPrefix() throws {
      func block(_ tail: String) -> MessageTextBlocksView {
        .init(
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
      chk(grewOK, text.text.isEmpty, view.control.fittingSize(for: 180) == nil)
    }
  }
#endif
