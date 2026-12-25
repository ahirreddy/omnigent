import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentWorkspaceUI
import Synchronization
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

private typealias Row = OmnigentUIComponents.Row

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
#elseif os(iOS)
  import Observation
  import OmnigentViewTesting
  import UIKit
#endif

nonisolated func req<Val>(_ val: Val?, loc: SourceLocation = #_sourceLocation) throws -> Val {
  try #require(val, sourceLocation: loc)
}
nonisolated func also<Val>(
  _ act: () throws -> Void, _ val: @autoclosure () throws -> Val
) rethrows -> Val {
  try act()
  return try val()
}
nonisolated func parseMD(_ src: String) -> [MarkdownBlock] { MarkdownParser.parse(src) }
nonisolated func firstPara(_ src: String) throws -> AttributedString {
  try req(parseMD(src).first.flatMap { if case .paragraph(let txt) = $0 { txt } else { nil } })
}
nonisolated func folder(_ files: Set<String> = [], _ dirs: Set<String> = [], full: Bool = true)
  -> WorkspaceFolderListing
{
  WorkspaceFolderListing(files: files, folders: dirs, isComplete: full)
}
nonisolated func exURL(_ path: String) throws -> URL { try reqURL("https://example.com/\(path)") }
nonisolated func rep(_ str: String, _ cnt: Int) -> String { String(repeating: str, count: cnt) }
nonisolated func rng(_ loc: Int, _ len: Int) -> NSRange { NSRange(location: loc, length: len) }
nonisolated func pos(_ xPos: CGFloat, _ yPos: CGFloat) -> CGPoint { CGPoint(x: xPos, y: yPos) }
nonisolated func attr(_ str: String) -> AttributedString { AttributedString(str) }
extension AttributedString {
  nonisolated func str(_ run: Runs.Run) -> String { String(self[run.range].characters) }
}

@Suite("Markdown parsing, paths, links, math, exports & CLI models")
@MainActor struct MarkdownParsingAndModelTests {
  @Test func highlightingCachesSafeURLsAndMarks() throws {
    typealias High = CodeHighlighting
    func utf(_ raw: [UInt16], _ sub: Range<Int>) -> String {
      String(decoding: raw[sub], as: UTF16.self)
    }
    func tok(_ code: String, _ lang: String? = "swift") -> [(CodeToken, String)] {
      let raw = Array(code.utf16)
      return High.spans(code, language: lang).map { ($0.token, utf(raw, $0.range)) }
    }
    let (pal, src, uni) = (CLIPalette.fallback, "let x = 1 // hi", "é let x = 1\n// 🙂 note\n")
    let (hiC, spC, smp) = (
      CodeHighlightCache(limit: 4), CodeSpanCache(limit: 4), #"let x = "y" // z"#
    )
    let diff = tok("--- a/x\n+++ b/x\n@@ -1 +1 @@\n-old\n+new\n same", "diff")
    let cli = CLICodeHighlightCache(limit: 4).attributed(src, language: "swift", palette: pal)
    let cliRuns = cli.runs.map { (cli.str($0), $0.foregroundColor) }
    let col = hiC.attributed("let x", language: "swift", scheme: .light)
    let (hit, uniSp) = (spC.spans(smp, language: "swift"), High.spans(uni, language: "swift"))
    let uCol = High.attributed(uni, spans: uniSp) { _ in .red }
    let rawSpans: [(CodeToken, Range<Int>)] = [
      (.inserted, 0..<2), (.deleted, 1..<3), (.header, 4..<6), (.header, 5..<40),
    ]
    let safe = High.attributed("abcdef", spans: rawSpans.map(CodeSpan.init)) {
      $0 == .inserted ? .green : .blue
    }
    let safePara = try firstPara(
      "[click](javascript:alert(1)) ![pic](https://example.com/p.png) ![](https://example.com/q)")
    let plain = String(safePara.characters)
    let links = safePara.runs.compactMap(\.link).map(\.absoluteString)
    let hiQuote = parseMD("> 🐚 See **guide** [now](https://example.org). ").first?.highlighting(
      "GUIDE NOW")
    let markedPara = try req(
      hiQuote.flatMap {
        if case .quote(let kids) = $0, case .paragraph(let txt) = kids.first { txt } else { nil }
      })
    let (marked, utf16) = (markedPara.runs.filter { $0.backgroundColor != nil }, Array(uni.utf16))
    let cliCols = [("let", pal.italic.color), ("// hi", pal.dim.color), (" x = ", pal.body.color)]
    let badURLs = [
      "javascript:alert(1)", "file:///etc/passwd", "data:text/html,x", "http:///no-host",
      "vbscript:x", "", "not a url", "omnigent-file:open?path=x",
    ]
    #expect(
      tok(src).map(\.0) == [.syntax(.keyword), .syntax(.number), .syntax(.comment)]
        && tok("const a = 'b'", "ts title=app.ts").map(\.1) == ["const", "'b'"]
        && tok("anything goes", "brainfuck").isEmpty && tok("let x = 1", nil).isEmpty
        && High.supports("PY") && !High.supports("mermaid")
        && diff.map(\.0) == [.header, .header, .header, .deleted, .inserted]
        && diff.map(\.1) == ["--- a/x", "+++ b/x", "@@ -1 +1 @@", "-old", "+new"]
        && cliCols.allSatisfy { exp in cliRuns.first { $0.0 == exp.0 }?.1 == exp.1 }
        && CLICodeHighlightCache.color(.inserted, pal) == pal.added
        && hiC.attributed("x", language: "text", scheme: .dark) == nil
        && col?.runs.contains { $0.foregroundColor != nil } == true
        && col.map { String($0.characters) } == "let x" && hit == High.spans(smp, language: "swift")
        && spC.spans(smp, language: "Swift extra") == hit
        && spC.spans(smp, language: "text").isEmpty && !uniSp.isEmpty
        && String(uCol.characters) == uni
        && uCol.runs.filter { $0.foregroundColor == .red }.map { uCol.str($0) }
          == uniSp.map { utf(utf16, $0.range) }
        && safe.runs.map { safe.str($0) } == ["ab", "cd", "ef"]
        && safe.runs.map(\.foregroundColor) == [.green, nil, .blue]
        && ["https://example.com", "HTTP://example.com/x", "mailto:a@example.com"].allSatisfy {
          MarkdownParser.safeURL($0) != nil
        } && badURLs.allSatisfy { MarkdownParser.safeURL($0) == nil }
        && ["click", "[Image: pic]", "[Image]"].allSatisfy(plain.contains) && links.count == 2
        && links.allSatisfy { $0.hasPrefix("https://example.com") }
        && marked.map { markedPara.str($0) }.joined() == "guide now"
        && marked.first?.inlinePresentationIntent?.contains(.stronglyEmphasized) == true
        && marked.last?.link?.absoluteString == "https://example.org"
        && NativeViewContext().markdownOutputRendering == .rich)
    let argDomain = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
    try #require(argDomain[MessageTextSurface.key] == nil, "the run chose a text surface")
    try withScratchDefaults("message-text") { defs in
      let def = MessageTextSurface(defaults: defs)
      defs.set("textkit", forKey: MessageTextSurface.key)
      #expect(def == .raster && MessageTextSurface(defaults: defs) == .textKit)
    }
  }
  @Test func workspacePathsPreviewCacheAndLinkGeometry() async throws {
    typealias Paths = OmnigentUIComponents.WorkspacePaths
    let (citeA, citeB) = (Paths.citation("src/a.ts:12:5"), Paths.citation("lib.rs#L40C2"))
    let target = WorkspaceFileTarget(path: "src/a b.ts", line: 4, column: 2)
    let webURL = try reqURL("https://x.test")
    let parsed = try firstPara(
      "See `src/a.ts:3`, `npm test`, [the doc](docs/x.md) and [`/recheck`](https://example.com).")
    let tagged = parsed.runs.compactMap { run in
      run[WorkspacePathAttribute.self].map { ($0, run[WorkspacePathIsExplicitAttribute.self]) }
    }
    let web = parsed.runs.filter { $0.link != nil }
    let parses = Mutex(0)
    let previews = WorkspaceMarkdownPreviews(entryLimit: 2, byteLimit: 6) {
      also({ parses.withLock { $0 += 1 } }, parseMD($0))
    }
    let cancelled = Task {
      try? await Task.sleep(for: .seconds(30))
      return await previews.prepare("abandoned")
    }
    cancelled.cancel()
    let cancelledRes = await cancelled.value
    for (batch, want) in [
      (["a", "bb", "a", "ccc", "a", "bb"], 4), (["12345", "bb", "1234567", "1234567"], 8),
      (["é", "e\u{301}", "é"], 10),
    ] {
      for src in batch { _ = await previews.prepare(src) }
      #expect(parses.withLock { $0 } == want)
    }
    func mkAttr(_ items: [(String, String?)]) -> AttributedString {
      items.reduce(into: AttributedString()) { out, item in
        var piece = attr(item.0)
        if let addr = item.1 { piece.link = URL(string: addr) }
        out.append(piece)
      }
    }
    func span(_ para: Int, _ sub: Range<Int>) -> LinkSpan { LinkSpan(paragraph: para, range: sub) }
    var (content, codeSpan) = (attr("🌿\n"), attr("span"))
    codeSpan.inlinePresentationIntent = .code
    content.append(codeSpan)
    for path in ["one.md", "two.md"] {
      var label = attr("🐚")
      label[WorkspacePathAttribute.self] = path
      content.append(label)
    }
    let root = "/home/u/ws/"
    let resCases: [(String, String?, String?, String?)] = [
      ("src/a.ts", nil, nil, "src/a.ts"), ("/home/u/ws/src/a.ts", root, nil, "src/a.ts"),
      ("~/ws/a.md", root, "/home/u", "a.md"), ("/etc/hosts", root, nil, nil),
      ("/home/u/ws", root, nil, nil), ("/home/u/ws/../x", root, nil, nil),
      ("/home/u/ws/a.ts", nil, nil, nil), ("C:\\x", root, nil, nil),
    ]
    let geoCases: [([(String, String?)], [LinkSpan])] = [
      ([("plain\nwords", nil)], []),
      ([("Caf\u{00E9} \u{1F600} ", nil), ("link", "https://a.test")], [span(0, 8..<12)]),
      (
        [("a ", nil), ("one\ntwo\n", "https://a.test"), ("three", nil)],
        [span(0, 2..<5), span(1, 0..<3)]
      ),
      ([("one\r\ntwo\r", nil), ("\nthe site", "https://a.test")], [span(2, 0..<8)]),
    ]
    #expect(
      (citeA.path, citeA.line, citeA.column) == ("src/a.ts", 12, 5)
        && (Paths.citation("notes.md:12-18").line, Paths.citation("README.md").line) == (12, nil)
        && (citeB.path, citeB.column) == ("lib.rs", 2) && Paths.mayCite("/ws/src/a.ts:3")
        && !Paths.mayCite("/usr/bin/env python"))
    #expect(
      [
        ("src/components/App.tsx", true), ("docs/Design Notes.md", true),
        ("git diff src/app", false), ("useState", false), ("../etc/passwd", false),
        ("a//b", false), ("https://x.test/a", false),
      ].allSatisfy { Paths.looksLikeRelativePath($0.0) == $0.1 }
        && resCases.allSatisfy { Paths.resolve($0.0, root: $0.1, home: $0.2) == $0.3 }
        && [
          ("src/My%20File.md", "src/My File.md"), ("notes.md:12", "notes.md:12"),
          ("file:///ws/a.ts#L3", "/ws/a.ts#L3"), ("file://other.example/etc/hosts", nil),
          ("file://localhost/etc/hosts", nil), ("mailto:x@y.z", nil), ("#section", nil),
          ("//cdn.test/x", nil),
        ].allSatisfy { Paths.linkedPath($0.0) == $0.1 })
    #expect(
      target.url.flatMap(WorkspaceFileTarget.init(url:)) == target
        && WorkspaceFileTarget(url: webURL) == nil
        && tagged.map(\.0) == ["src/a.ts:3", "docs/x.md"] && tagged.map(\.1) == [nil, true]
        && web.map { $0.link?.absoluteString } == ["https://example.com"]
        && web.first?.inlinePresentationIntent?.contains(.code) == true && cancelledRes == nil
        && geoCases.allSatisfy { LinkGeometry.spans(in: mkAttr($0.0)) == $0.1 }
        && LinkGeometry.fileCitations(in: content) { $0.inlinePresentationIntent == .code } == [
          .init(span: span(1, 1..<3), path: "one.md"), .init(span: span(1, 3..<5), path: "two.md"),
        ] && LinkGeometry.linkedPositions(in: [9, 8, 7, 6, 5, 4, 3], links: [4..<8]) == [2..<6])
  }
  @Test func workspaceFileLinksCheckOpenAndCancel() async throws {
    typealias Target = WorkspaceFileTarget
    func tgt(_ path: String, _ line: Int? = nil) -> Target { Target(path: path, line: line) }
    var (listed, opened, external): ([String], [Target], [URL]) = ([], [], [])
    let links = WorkspaceFileLinks(
      root: { "/home/u/ws" }, home: { "/home/u" },
      listFolder: { dir in
        listed.append(dir)
        guard let names = ["src": Set(["a.ts", "b.ts"]), "": Set(["README.md"])][dir] else {
          throw URLError(.fileDoesNotExist)
        }
        return folder(names, dir.isEmpty ? ["src"] : [])
      }, open: { opened.append($0) })
    let cited = [
      ("src/a.ts:3", false), ("src/b.ts", false), ("src/missing.ts", false), ("README.md", true),
      ("lib/x.rs", false), ("src/", true),
    ].map { CitedPath(text: $0.0, explicit: $0.1) }
    let beforeCheck = links.target(for: "src/a.ts:3", explicit: false) == nil
    for _ in 0..<2 { await links.check(cited) }
    var srcAttr = attr("src/a.ts")
    srcAttr[WorkspacePathAttribute.self] = "src/a.ts:9"
    let openAct = links.openURLAction { external.append($0) }
    for url in [try req(links.linking(srcAttr).runs.first?.link), try reqURL("https://x.test")] {
      openAct(url)
    }
    let dirTgt = links.target(for: "src/", explicit: true)
    let tgtCases: [(String, Bool, Target?)] = [
      ("src/a.ts:3", false, tgt("src/a.ts", 3)), ("/home/u/ws/src/b.ts", false, tgt("src/b.ts")),
      ("~/ws/src/b.ts", false, tgt("src/b.ts")), ("~/other/b.ts", false, nil),
      ("src/missing.ts", false, nil), ("README.md", true, tgt("README.md")),
      ("README.md", false, nil), ("src", false, nil),
    ]
    #expect(
      beforeCheck && tgtCases.allSatisfy { links.target(for: $0.0, explicit: $0.1) == $0.2 }
        && listed == ["", "lib", "src"] && links.failures["lib"] != nil
        && dirTgt == Target(path: "src", isFolder: true)
        && dirTgt?.url.flatMap(Target.init(url:)) == dirTgt && opened == [tgt("src/a.ts", 9)]
        && external.map(\.absoluteString) == ["https://x.test"])
    let (workDir, owns, cancel) = (EditedValue<String?>(nil), EditedValue(true), EditedValue(true))
    var (hostListed, hostOpened, reports): ([String], [Target], [String]) = ([], [], [])
    var calls = 0
    let hostLinks = WorkspaceFileLinks(
      root: { workDir.value }, home: { "/home/example" }, canBrowseHost: { owns.value },
      listFolder: { path in also({ hostListed.append(path) }, folder(["notes.md"], ["docs"])) },
      open: { hostOpened.append($0) })
    let hostCited = [
      CitedPath(text: "~/other/notes.md:7", explicit: false),
      CitedPath(text: "/docs", explicit: true),
    ]
    await hostLinks.check(hostCited)
    let beforeDir =
      hostLinks.copyPath(for: "docs/missing.md:12:3") == "docs/missing.md" && hostListed.isEmpty
    workDir.value = "/work/repo"
    await hostLinks.check(hostCited)
    let noteTgt = try req(hostLinks.target(for: "~/other/notes.md:7", explicit: false))
    hostLinks.open(noteTgt)
    owns.value = false
    hostLinks.open(noteTgt)
    let reportLinks = WorkspaceFileLinks(
      root: { "/work/repo" }, home: { nil }, canBrowseHost: { true },
      report: { reports.append($0) },
      listFolder: {
        if $0 == "/offline" { throw URLError(.notConnectedToInternet) }
        return folder([], [], full: $0 != "/partial")
      }, open: { _ in Issue.record("opened unavailable") })
    let badCited = [
      "/outside/lost.txt", "/partial/unknown.txt", "/offline/unknown.txt",
      "/work/repo/../elsewhere.txt",
    ].map { CitedPath(text: $0, explicit: true) }
    await reportLinks.check(badCited)
    let reportOpen = reportLinks.openURLAction { _ in Issue.record("escaped") }
    for idx in [0, 3] { reportOpen(try req(reportLinks.link(for: badCited[idx]))) }
    let cancelLinks = WorkspaceFileLinks(
      root: { "/repo" }, home: { "/home" },
      listFolder: { _ in
        calls += 1
        if cancel.value { throw CancellationError() }
        return folder(["a.txt"])
      }, open: { _ in })
    let txtCited = [CitedPath(text: "src/a.txt", explicit: false)]
    await cancelLinks.check(txtCited)
    let beforeRetry =
      cancelLinks.failures.isEmpty && cancelLinks.target(for: "src/a.txt", explicit: false) == nil
    cancel.value = false
    await cancelLinks.check(txtCited)
    #expect(
      beforeDir && hostLinks.copyPath(for: "docs/missing.md#L12") == "/work/repo/docs/missing.md"
        && hostLinks.copyPath(for: "~/notes.md:1") == "/home/example/notes.md"
        && hostLinks.copyPath(for: "/outside/file:20") == "/outside/file"
        && hostListed == ["/", "/home/example/other"]
        && noteTgt == tgt("/home/example/other/notes.md", 7)
        && hostLinks.link(for: hostCited[0]) == nil && hostOpened == [noteTgt]
        && reportLinks.link(for: badCited[1]) == nil && reportLinks.link(for: badCited[2]) == nil
        && reports.count == 2 && reports[0].contains("/outside/lost.txt")
        && reports[1].contains("does not resolve") && beforeRetry && calls == 2
        && cancelLinks.target(for: "src/a.txt", explicit: false)?.path == "src/a.txt")
  }
  @Test func mediaMathAutolinksAndPRRefs() async throws {
    let data = "data:image/png;base64,iVBORw0KGgo="
    for src in ["![svg](data:image/svg+xml;base64,PHN2Zz4=)", "Text ![a](docs/a.png)"] {
      _ = try firstPara(src)
    }
    let vidLinks = WorkspaceFileLinks(
      root: { "/work" }, home: { nil }, listFolder: { _ in folder(["demo.webm"], ["folder.mov"]) },
      videoSource: SampleWorkspaceDataSource(), open: { _ in })
    let vPaths = ["demo.webm", "/work/demo.webm", "folder.mov", "absent.webm", "/elsewhere/a.mov"]
    let videos = vPaths.map { MarkdownVideoLink(.workspace($0), title: $0) }
    let emptyPlayable = MarkdownVideoRow.playable(videos, with: vidLinks).isEmpty
    await vidLinks.check(vPaths.map { CitedPath(text: $0, explicit: true) })
    let mathPara = try firstPara("Area \\(\\pi r^2\\) costs $5 or $6.")
    func urls(_ text: AttributedString) -> [String] {
      text.runs.compactMap(\.link).map(\.absoluteString)
    }
    let parsedLinks = try firstPara(
      "Open https://a.test/x or [the site](https://b.test). Not `https://c.test` though.")
    let prURL = "https://example.com/project/pull/42"
    let dups = ChatPullRequestReferences(links: [
      (42, prURL), (42, prURL.uppercased() + "/?q=1#top"), (7, "javascript:alert(1)"),
    ])
    let scope = ChatPullRequestReferences(workspaceHost: "github.com", links: [(42, prURL)])
    let prSrc =
      "Fix **#42**, example/app#99, 変更#42です.\n`#42` [#42](https://example.com) docs/README#42 https://example.com/#42 \\#42\n```\n#42\n```"
    var state = TranscriptFixture.conv([TranscriptFixture.answer("answer", "See #42.")])
    let memo = TranscriptLayoutMemo()
    let beforePR = memo.entries(for: state).first?.decorations["answer"]?.linkedText == nil
    state.chatPullRequestReferences = ChatPullRequestReferences(links: [(42, prURL)])
    #expect(
      parseMD("![arch](docs/arch.png)") == [.image(source: "docs/arch.png", alt: "arch")]
        && parseMD("![dot](\(data))") == [.image(source: data, alt: "dot")] && emptyPlayable
        && MarkdownVideoRow.playable(videos, with: vidLinks) == [videos[0]]
        && parseMD("$$\nx^2 + 1\n$$") == [.math("x^2 + 1")]
        && parseMD("$$E = mc^2$$") == [.math("E = mc^2")]
        && parseMD("```\n$$x$$\n```") == [.code(language: nil, code: "$$x$$")]
        && String(mathPara.characters) == "Area π r² costs $5 or $6."
        && mathPara.runs.contains { $0[MathSpanAttribute.self] == "\\pi r^2" }
        && MarkdownMath.delimited("`` a ` $x$ `` and `b").contains("$x$")
        && [
          ("\\alpha + \\beta \\leq \\infty", "α + β ≤ ∞"), ("\\frac{a+b}{2}", "(a+b)/2"),
          ("\\sqrt{x}", "√x"), ("\\mathbb{R}^n", "ℝⁿ"),
        ].allSatisfy { MathText.unicode($0.0) == $0.1 }
        && [
          (
            "See https://example.com/a?b=1, then (http://x.test/y). Done",
            ["https://example.com/a?b=1", "http://x.test/y"]
          ),
          (
            "https://en.wikipedia.org/wiki/Swift_(language)",
            ["https://en.wikipedia.org/wiki/Swift_(language)"]
          ), ("[https://x.test/a]", ["https://x.test/a"]), ("https:// and http://.", []),
        ].allSatisfy { urls(MarkdownAutolink.linking($0.0)) == $0.1 }
        && urls(parsedLinks) == ["https://a.test/x", "https://b.test"]
        && dups.resolve("See #42 and #7.")?.spans.map(\.link?.absoluteString) == [prURL]
        && ChatPullRequestReferences(links: [
          (42, prURL), (42, "https://example.com/another/pull/42"),
        ]).resolve("#42") == nil
        && scope.resolve(prSrc)?.spans.map(\.link?.absoluteString) == [
          prURL, "https://github.com/example/app/pull/99", prURL,
        ] && beforePR
        && memo.entries(for: state).first?.decorations["answer"]?.linkedText?.spans.count == 1)
  }
  @Test func streamingCachesWarmupAndExports() async {
    let reply =
      "# Plan\nThe path **coalesces** `OnceCell` and [link](https://example.com).\nLine two.\n\nSetext\n------\n\n1. First *em*\n\n2. Loose\n   cont\n\n- [x] done\n- [ ] open\n  - nest\n\n> Quote\nlazy\n\n> Two\n\n```swift\nfunc run() {\n\n    _ = 1\n}\n```\n\n    indented\n\n| Col | Val |\n| :-- | --: |\n| a   | 1   |\n\n<div>raw</div>\n\n***\n\n~~strike~~ ![alt](https://example.com/i.png)\nTitle\n====="
    func chunks(_ text: String, size: Int) -> [String] {
      var (out, end): ([String], String.Index) = ([], text.startIndex)
      while end < text.endIndex {
        end = text.index(end, offsetBy: size, limitedBy: text.endIndex) ?? text.endIndex
        out.append(String(text[..<end]))
      }
      return out
    }
    func blkStream() -> MarkdownStream<MarkdownBlock> {
      MarkdownStream(convert: MarkdownParser.blocks)
    }
    for (src, sizes, expectClosed) in [
      (reply, [1, 7, 50], true),
      ("See [the docs][docs].\n\nMore.\n\n[docs]: https://example.com/docs\n", [5], false),
    ] {
      for size in sizes {
        var bStream = blkStream()
        var sStream = MarkdownStream(convert: SourceTinting.spans)
        for prefix in chunks(src, size: size) {
          #expect(
            bStream.elements(for: prefix) == parseMD(prefix)
              && sStream.elements(for: prefix) == SourceTinting.spans(in: prefix))
        }
        if expectClosed { #expect(bStream.closedCount > 10 && sStream.closedLength > 0) }
      }
    }
    var (stream, shrink, listStream) = (blkStream(), blkStream(), blkStream())
    _ = stream.elements(for: "First.\n\nSecond.\n\nThird\n")
    let (replaced, listFull, memo) = (
      "Another.\n\n- item\n", "1. one\n2. two\n\n3. three", MarkdownRenderMemo()
    )
    let beforeReplace = stream.closedCount == 2
    _ = listStream.elements(for: "1. one\n2. two\n\n3")
    let streamed = memo.blocks(for: reply, isStreaming: true)
    #expect(
      beforeReplace && stream.elements(for: replaced) == parseMD(replaced)
        && stream.closedCount == 1
        && ["```math\nx\n```", "`x` is", "`x", "[a]: https://example.com", "[a] b"].allSatisfy {
          shrink.elements(for: $0) == parseMD($0)
        } && listStream.closedCount == 0 && listStream.elements(for: listFull) == parseMD(listFull)
        && streamed == parseMD(reply) && memo.blocks(for: reply, isStreaming: false) == streamed)
    var (bounded, made) = (BoundedCache<Int, String>(limit: 3), [] as [Int])
    for key in 0..<10 { _ = bounded.value(for: key) { also({ made.append(key) }, "\(key)") } }
    _ = bounded.value(for: 9) { "again" }
    _ = bounded.value(for: 0) { also({ made.append(0) }, "0") }
    func uniqueReply(_ name: String) -> String {
      "# \(name) \(UUID().uuidString)\n\n```swift\nlet v = \"\(name)\"\n```\n"
    }
    let (cache, sharedText) = (MarkdownCache(limit: 2), uniqueReply("shared"))
    let parsed = await Task.detached { cache.blocks(for: sharedText) }.value
    let texts = (0..<3).map { "Paragraph \($0)." }
    for item in texts { _ = cache.blocks(for: item) }
    let (older, newer, live, warmup) = (
      uniqueReply("older"), uniqueReply("newer"), uniqueReply("streaming"), MarkdownWarmup()
    )
    var rows = [
      TranscriptFixture.user("u1", "Q"), TranscriptFixture.answer("a1", older),
      TranscriptFixture.answer("a2", newer),
      Row(id: "a3", role: .assistant, text: live, isStreaming: true),
    ]
    let mdCache = MarkdownCache.shared
    #expect(
      bounded.count == 3 && made == Array(0..<10) + [0] && parsed == parseMD(sharedText)
        && !cache.contains(texts[0]) && cache.contains(texts[2]) && warmup.warm(rows) != nil
        && warmup.handedCount == 2)
    await warmup.settle()
    #expect(
      mdCache.contains(older) && mdCache.contains(newer) && !mdCache.contains(live)
        && CodeSpanCache.shared.contains("let v = \"newer\"", language: "swift")
        && warmup.warm(rows) == nil)
    rows[3].isStreaming = false
    warmup.warm(rows)
    await warmup.settle()
    warmup.warm(
      (0..<6).map { TranscriptFixture.answer("p\($0)", uniqueReply("page \($0)")) } + rows)
    let table = MarkdownTable(
      header: ["Name", "Note"],
      rows: [["a|b", "says \"hi\", twice"], ["tab\there", "two\nlines"], ["short"]],
      alignments: [.leading, .trailing])
    typealias Tbl = MarkdownTableText
    let extCases: [(String?, String)] = [
      ("Python", "py"), ("c++", "cpp"), ("swift title=a.swift", "swift"), (nil, "txt"),
    ]
    #expect(
      mdCache.contains(live) && warmup.handedCount == 9
        && Tbl.markdown(table)
          == "| Name | Note |\n| --- | ---: |\n| a\\|b | says \"hi\", twice |\n| tab\there | two lines |\n| short |  |\n"
        && Tbl.csv(table)
          == "Name,Note\na|b,\"says \"\"hi\"\", twice\"\ntab\there,\"two\nlines\"\nshort,\n"
        && Tbl.tsv(table) == "Name\tNote\na|b\tsays \"hi\", twice\ntab here\ttwo lines\nshort\t\n"
        && extCases.allSatisfy { CodeFileExtension.for($0.0) == $0.1 })
  }
  @Test func cliDiffsAndPreferences() throws {
    func diffRows(_ file: CLIDiffFile) -> [String] {
      file.rows.map { "\($0.number.map(String.init) ?? "_")\(CLIDiffRows.sign($0.kind))\($0.text)" }
    }
    func parseDiff(_ src: String) throws -> [CLIDiffFile] {
      CLIDiffFile.files(in: try req(DiffSummary.parse(src)))
    }
    let file = try req(
      try parseDiff(
        "diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -3,3 +3,3 @@\n keep\n-old\n+new\n\\ No newline at end of file\n@@ -20 +20,2 @@\n far\n+added"
      ).first)
    let patchFiles = try parseDiff(
      "apply_patch <<'EOF'\n*** Begin Patch\n*** Add File: new.txt\n+one\n+two\n*** Delete File: old.txt\n*** Update File: kept.txt\n@@\n same\n+more\n\n*** End Patch\nEOF"
    )
    let row = CLIDiffFile.Row(kind: .added, number: nil, text: "x")
    func diffFile(_ path: String, _ cnt: Int) -> CLIDiffFile {
      .init(path: path, change: .edited, rows: Array(repeating: row, count: cnt))
    }
    #expect(
      (file.path, file.verb, file.added, file.removed) == ("a.txt", "Edited", 2, 1)
        && diffRows(file) == ["3 keep", "4-old", "4+new", "_ \u{22EE}", "20 far", "21+added"]
        && patchFiles.map(\.path) == ["new.txt", "old.txt", "kept.txt"]
        && patchFiles.map(\.verb) == ["Added", "Deleted", "Edited"]
        && diffRows(patchFiles[0]) == ["1+one", "2+two"] && patchFiles[1].rows.isEmpty
        && diffRows(patchFiles[2]) == ["_ same", "_+more"]
        && CLIDiffFiles.rows(of: [diffFile("a", 3), diffFile("b", 2)], limit: 4).map(\.count) == [
          3, 1,
        ])
    try withScratchDefaults("cli-style") { defs in
      typealias Prefs = TranscriptPreferences
      let prefs = Prefs(defaults: defs)
      let chatLook = prefs.appearance(style: .chat, hasHinge: false)
      let cliLook = prefs.appearance(style: .cli, hasHinge: false)
      #expect(
        (TranscriptStyle.chat.toggled, TranscriptStyle.cli.toggled, prefs.style) == (
          .cli, .chat, .chat
        ) && prefs.contentWidth(for: .chat) == .reading
          && prefs.contentWidth(for: .chat, hasHinge: true) == .edgeToEdge
          && prefs.contentWidth(for: .cli) == .edgeToEdge
          && prefs.outputRendering(for: .chat) == .rich
          && prefs.outputRendering(for: .cli) == .styled
          && (chatLook.contentWidth, chatLook.outputRendering) == (.reading, .rich)
          && (cliLook.contentWidth, cliLook.outputRendering) == (.edgeToEdge, .styled))
      (prefs.style, prefs.outputRendering, prefs.contentWidth, prefs.fontSize) = (
        .cli, .styled, .wide, 15
      )
      _ = (
        prefs.setContentWidth(.reading, for: .chat), prefs.setOutputRendering(.plain, for: .chat)
      )
      let (reloaded, bad) = (Prefs(defaults: defs), try makeScratchDefaults("cli-bad"))
      _ = (bad.set("terminal", forKey: Prefs.styleKey), bad.set(99.0, forKey: Prefs.fontSizeKey))
      let (fallback, winStore) = (Prefs(defaults: bad), TranscriptWindowStyleStore())
      var stored = "unset"
      winStore.storage = NativeValue(get: { stored }, set: { stored = $0 })
      let ctrl = TranscriptWindowControls(style: .chat, preferences: prefs, window: winStore)
      ctrl.setStyle(.cli)
      let cliStored = stored
      ctrl.setStyle(.chat)
      let canvas = SRGB(hex: 0xFFFFFF)
      let adj = SRGB(hex: 0xFFE680).ensuringContrast(4.5, against: [canvas])
      #expect(
        (reloaded.style, reloaded.contentWidth, reloaded.fontSize) == (.cli, .wide, 15)
          && (reloaded.outputRendering(for: .chat), reloaded.contentWidth(for: .chat)) == (
            .plain, .reading
          )
          && (fallback.style, fallback.fontSize, fallback.readErrors.count) == (
            .chat, TranscriptAppearance.defaultFontSize, 2
          ) && ctrl == TranscriptWindowControls(style: .chat, preferences: prefs, window: winStore)
          && ctrl != TranscriptWindowControls(style: .cli, preferences: prefs, window: winStore)
          && cliStored == "cli" && stored.isEmpty && SRGB.contrast(adj, canvas) >= 4.5
          && adj.red >= adj.green && adj.green >= adj.blue)
    }
  }
  @Test func cliLayoutTintingAndDocs() throws {
    let finished = Date(timeIntervalSince1970: 1_000)
    let blocks = CLILayout.blocks(
      TurnLayout.segments(
        TranscriptLayout.items(for: [
          TranscriptFixture.user("u1", "hi"),
          TranscriptFixture.answer("a1", "Got it.", responseID: "r1"),
          TranscriptFixture.user("u2", "again"),
          Row(id: "a2", role: .assistant, text: "Working", isStreaming: true, responseId: "r2"),
        ]), isRunning: true),
      durations: ["r1": 12, "r2": 3], timestamps: ["a1": finished], isRunning: true, now: finished)
    let footers = blocks.compactMap { if case .footer(_, let text) = $0 { text } else { nil } }
    if case .segment? = blocks.last {} else { Issue.record("expected live segment last") }
    let pal = CLIPalette(theme: .nord, dark: true, increasedContrast: false)
    let source =
      "## Caf\u{00E9} \u{1F600}\n\nSome **bold**, *it*, `code`, [a link](https://example.com) and https://b.test/y.\n"
    let spans = SourceTinting.spans(in: source)
    let tinted = SourceTinting.attributed(source, spans: spans, palette: pal, cursor: false)
    let linkPara = try firstPara("[A link](https://example.com) and https://example.org")
    let kept = try firstPara("one **two\nthree** four").keepingSoftBreaks
    func cliStyle(_ dark: Bool) -> CLITextStyle {
      CLITextStyle(
        points: 13, scale: 2,
        palette: CLIPalette(theme: .nord, dark: dark, increasedContrast: false))
    }
    let (docCache, darkStyle, lightStyle) = (
      CLITextDocuments(limit: 8), cliStyle(true), cliStyle(false)
    )
    let msgPal = MessageTextPalette(
      MessageTextStyle(environment: NativeViewContext(), code: MessageCodeFont()))
    let keyA = CLITextKey(spec: .styled("Alpha"), style: darkStyle, width: 320)
    let docA = docCache.document(for: keyA, palette: msgPal)
    let sameDoc = docCache.document(for: keyA, palette: msgPal) === docA && docCache.count == 1
    let docB = docCache.document(
      for: CLITextKey(spec: .styled("Alpha"), style: lightStyle, width: 320), palette: msgPal)
    let build = CLITextBuilder.build(
      .styled(
        "- First\n- Second\n\n> Quoted one\n> Quoted two\n\n| Column Alpha | Column Beta | Column Gamma | Column Delta |\n| --- | --- | --- | --- |\n| Value 111111 | Value 22222 | Value 333333 | Value 444444 |"
      ), style: darkStyle)
    let narrow = CLITextLayout.layOut(build, width: 180, metrics: darkStyle.metrics)
    let wide = CLITextLayout.layOut(build, width: 900, metrics: darkStyle.metrics)
    let specs: [CLITextSpec] = [
      .styled("Hello **world**"), .plain("raw"), .prompt("ask"), .footer("Worked for 2s"),
    ]
    #expect(
      footers == ["Worked for 12s \u{2022} \(MessageTimestamp.format(finished, now: finished))"]
        && String(CLIInline.styled(linkPara, palette: pal).characters)
          == "A link (https://example.com) and https://example.org"
        && String(kept.characters) == "one two\nthree four"
        && kept.runs.contains { $0.inlinePresentationIntent == .stronglyEmphasized }
        && String(tinted.characters) == source
        && Set(tinted.runs.compactMap { $0.link?.absoluteString }) == [
          "https://example.com", "https://b.test/y",
        ]
        && String(
          SourceTinting.attributed(source, spans: spans, palette: pal, cursor: true).characters)
          == source + CLICursor.glyph
        && specs.allSatisfy { CLITextSpec(key: $0.key) == $0 }
        && CLITextSpec(key: "r\u{1}123") == nil && CLITextSpec(key: "invalid") == nil && sameDoc
        && docB !== docA && docCache.cached(keyA) == nil && docCache.count == 1 && narrow.height > 0
        && wide.height > 0 && narrow.tops.count == build.units.count && !narrow.overflows.isEmpty
        && wide.overflows.isEmpty
        && narrow.decorations.contains { if case .markers(">", _, _) = $0 { true } else { false } })
  }
  @Test func cliToolArgumentsCallsAndExplored() {
    let args = CLIToolArguments("command: echo a\ndescription: Says a\ntwice\nworkdir: /repo")
    let jsonArgs = CLIToolArguments(#"{"b": ["x", "y"], "a": {"n": 2, "none": null}, "c": "text"}"#)
    let miniDiff = "--- a/x\n+++ b/x\n@@ -1 +1 @@\n-a\n+b"
    func entry(
      _ id: String = "c", _ tool: String, _ args: String, out: String? = nil, fail: Bool = false
    ) -> ToolEntry {
      ToolEntry(
        call: TranscriptFixture.toolCall(id, title: tool, summary: args),
        result: out.map {
          TranscriptFixture.toolResult("\(id)-res", callID: id, output: $0, isFailure: fail)
        })
    }
    let explored = CLIExploredLine.lines(
      for: [
        entry("a", "Read", "path: x/a"), entry("b", "Read", "path: x/b"),
        entry("c", "Grep", "path: src\npattern: q"),
        entry("d", "Read", "path: x/d", out: "no", fail: true), entry("e", "Read", "path: x/e"),
      ].map(CLIToolStep.init))
    let planSteps: [CLIPlanStep] = [
      .init(text: "A", status: .completed), .init(text: "B", status: .inProgress),
      .init(text: "C", status: .pending),
    ]
    let callCases: [(String, String, CLIToolCall)] = [
      ("shell", "command: /bin/bash -lc 'git status'", .command("git status")),
      ("Read", "file_path: a/b.swift\nlimit: 3", .read("a/b.swift")),
      ("Glob", "path: src\npattern: *.swift", .list("*.swift")),
      ("Grep", "pattern: x", .search(query: "x", path: nil)),
      ("Edit", "file_path: a.swift", .edit("a.swift")),
      ("github__search", "q: x", .other(name: "github.search", arguments: "q: x")),
      (
        "update_plan",
        "plan: status: done\nstep: A\nstatus: active\nstep: B\nstatus: odd\ntitle: C\nid: 9",
        .plan(note: nil, steps: planSteps)
      ),
    ]
    #expect(
      (args.value(["cmd", "command"]), args.value(["description"])) == ("echo a", "Says a\ntwice")
        && (jsonArgs.value(["a"]), jsonArgs.value(["b"])) == ("n: 2\nnone: ", "x\ny")
        && CLIToolArguments("note: plan: later\nplan: a: 1\nb: 2\na: 3\nmore\nb: 4").items("plan")
          == [["a": "1", "b": "2"], ["a": "3\nmore", "b": "4"]]
        && callCases.allSatisfy { CLIToolCall(tool: $0.0, arguments: $0.1) == $0.2 }
        && CLIToolStep(entry("c", "Edit", miniDiff)).diff?.added == 1
        && CLIToolStep(entry("c", "turn_diff", "", out: miniDiff)).diff?.removed == 1
        && CLIToolStep(entry("c", "shell", "command: git diff", out: miniDiff)).diff == nil
        && explored.map(\.id) == ["a", "c", "d", "e"]
        && explored.map(\.targets) == [["a", "b"], ["q"], ["d"], ["e"]]
        && explored.map(\.scope) == [nil, "src", nil, nil])
  }
}

#if os(macOS)
  @MainActor @Suite("Markdown tables on macOS", .serialized)
  struct MacMarkdownTableTests {
    private func sampleTable(rows: Int) -> String {
      (["| Step | Owner | Status | Latency (ms) | Notes |", "| --- | :---: | --- | ---: | --- |"]
        + (0..<rows).map {
          "| \($0 + 1) | team-\($0 % 4) | done | \($0 * 37 % 900) | `item_\($0)` with **bold** |"
        })
        .joined(separator: "\n")
    }
    @Test func expandedTableScrollLinksAndExports() async throws {
      let url = try reqURL("https://example.org/guide")
      var (guide, cite) = (attr("Read the guide"), attr("Sources/Guide.swift"))
      (guide.link, cite[WorkspacePathAttribute.self]) = (url, "Sources/Guide.swift")
      let table = MarkdownTable(
        header: [attr(rep("Context ", 12)), guide, "File"],
        rows: (0..<30).map { [attr("Row \($0)"), "Portland, OR", $0 == 0 ? cite : "Ready"] },
        alignments: [.leading, .center, .trailing])
      let log = HostLog()
      let ctx = NativeViewContext().setting(\.openURL, { log.add($0.absoluteString) })
      try await withWindow(
        MarkdownTableBlock(table: table).makeView(in: ctx), width: 480, height: 280
      ) { win in
        let expand = try win.button("markdown.table.expand")
        try win.click(expand)
        let panel = try req(win.activeWindow as? MacExpandedMarkdownTable)
        let (root, scroll) = (try req(panel.contentView), try win.first(NSScrollView.self))
        let fields = win.views(NSTextField.self)
        @MainActor func field(_ text: String) throws -> NSTextField {
          try req(fields.first { $0.stringValue == text })
        }
        let heading = try field("Read the guide")
        let row = try field("Row 8")
        let citeField = try field("Sources/Guide.swift")
        let copyBtn = try win.button("markdown.table.copy")
        let (barBefore, hdrBefore, rowBefore) = (
          copyBtn.frameIn(), heading.frameIn(), row.frameIn()
        )
        _ = (scroll.scrollTo(pos(400, 225)), win.settle())
        #expect(
          citeField.isSelectable && !citeField.isEditable && scroll.contentView.bounds.minX > 50
            && scroll.contentView.bounds.minY > 150
            && abs(heading.frameIn().minY - hdrBefore.minY) < 1
            && abs(row.frameIn().minY - rowBefore.minY) > 150 && copyBtn.frameIn() == barBefore)
        try win.click(
          axRect(
            try req(axLinks(in: heading).first { $0.accessibilityURL() == url }), in: panel,
            to: root
          ).center)
        try win.choose("Copy as CSV", in: try win.openMenu(copyBtn.frameIn(root).center))
        #expect(
          log.entries == [url.absoluteString] && copiedText()?.contains("\"Portland, OR\"") == true)
        let dlCenter = try win.button("markdown.table.download").frameIn(root).center
        for (item, needle) in [
          ("Download CSV", "\"Portland, OR\""), ("Download Markdown", "| Context"),
        ] {
          let dest = tempURL(UUID().uuidString)
          defer { try? FileManager.default.removeItem(at: dest) }
          SystemSideEffects.answer(panel: .OK, panelURL: dest)
          try win.choose(item, in: try win.openMenu(dlCenter))
          let wrote = await win.waitUntil { FileManager.default.fileExists(atPath: dest.path) }
          #expect(wrote && win.activeWindow === panel)
          #expect(try String(contentsOf: dest, encoding: .utf8).contains(needle))
          await win.settleTasks()
        }
        try win.clickButton(id: "markdown.table.done")
        let closedDone = win.activeWindow === win.window
        _ = try (win.click(expand), win.pressEscape())
        #expect(closedDone && win.activeWindow === win.window)
      }
    }
    @Test func cellReuseAndEditedLayoutParity() throws {
      let (first, second) = try (exURL("first"), exURL("second"))
      let cells = MacMarkdownTable.Cells()
      var opened: [URL] = []
      cells.openURL = { opened.append($0) }
      func showLink(_ url: URL) {
        var cap = attr("Read guide")
        cap.link = url
        cells.show(
          MarkdownTable(header: ["Reference"], rows: [[cap]], alignments: [.leading]),
          style: MessageTextFixture.style, deferFields: true)
      }
      showLink(first)
      let field = try cells.firstSubview(NSTextField.self)
      let (stale, canRecBefore) = (try req(axLinks(in: field).first), cells.canRecycle)
      showLink(second)
      try withWindow(cells, width: cells.frame.width, height: cells.frame.height) { win in
        let staleOK = !stale.accessibilityPerformPress()
        try win.click(
          axRect(try req(axLinks(in: field).first), in: win.window, to: win.host).center)
        cells.mountFields()
        #expect(
          canRecBefore && staleOK && opened == [second] && cells.subviews.count == 1
            && !cells.canRecycle)
      }
      let (editCells, code) = (MacMarkdownTable.Cells(), MessageCodeFont())
      var editTable = MarkdownTable(
        header: ["File", "Status"], rows: [["First", "Starting"]],
        alignments: [.leading, .trailing])
      var env = NativeViewContext()
      editCells.show(editTable, style: MessageTextStyle(environment: env, code: code))
      let firstCell = try editCells.firstSubview(NSTextField.self)
      for (index, path) in ["initial", "updated", "wrapped", "short"].enumerated() {
        var label = attr(index == 2 ? rep("long status ", 24) : "details")
        label.link = URL(string: "https://example.org/" + path)
        editTable.rows[0][1] = label
        if index == 2 {
          (editTable.alignments[1], editTable.rows) = (
            .center, editTable.rows + [["Second", "Pending"]]
          )
        } else if index == 3 {
          (env.colorScheme, _) = (.dark, editTable.rows.removeLast())
        }
        let (style, fresh) = (
          MessageTextStyle(environment: env, code: code), MacMarkdownTable.Cells()
        )
        for grid in [editCells, fresh] { grid.show(editTable, style: style) }
        for width: CGFloat in [280, 640, 310] {
          for grid in [editCells, fresh] { grid.fit(minimumWidth: width) }
          let actual = editCells.subviewsOf(NSTextField.self)
          let expected = fresh.subviewsOf(NSTextField.self)
          #expect(
            editCells.frame.size == fresh.frame.size && editCells.headerHeight == fresh.headerHeight
              && actual.count == expected.count && actual.first === firstCell
              && zip(actual, expected).allSatisfy {
                ($0.frame, $0.alignment, $0.attributedStringValue) == (
                  $1.frame, $1.alignment, $1.attributedStringValue
                )
              })
        }
      }
    }
    @Test func linkedCellDragGridAlignmentAppendAndScroll() throws {
      let (first, second) = try (exURL("first"), exURL("second"))
      var (guide, notes) = (attr("guide"), attr("notes"))
      (guide.link, notes.link) = (first, second)
      let richTable = MarkdownTable(
        header: ["Context", "Reference"],
        rows: [
          [attr(rep("context ", 16)), attr("Read a ") + guide + attr(" or the ") + notes + "."]
        ], alignments: [.leading, .leading])
      let linked = LinkedTextScreen(
        {
          MarkdownTableBlock(table: richTable, measurement: MacMarkdownTable.Measurement())
            .makeView(in: $0)
        }, width: 280)
      defer { linked.screen.close() }
      let grid = try linked.screen.first(MacMarkdownTable.Scroll.self)
      let cellField = try req(grid.cells.subviewsOf(NSTextField.self).last)
      _ = (cellField.scrollToVisible(cellField.bounds), linked.screen.settle())
      let (offset, links) = (grid.contentView.bounds.minX, axLinks(in: cellField))
      let guideAX = try req(links.first { $0.accessibilityURL() == first })
      let notesAX = try req(links.first { $0.accessibilityURL() == second })
      let rect = axRect(guideAX, in: linked.screen.window, to: linked.screen.host)
      try linked.screen.dragSelection(
        from: pos(rect.minX - 12, rect.midY), to: pos(rect.maxX + 12, rect.midY))
      let editor = try req(cellField.currentEditor() as? NSTextView)
      let sel = try req(Range(editor.selectedRange(), in: editor.string))
      let dragOK = offset > 0 && editor.string[sel].contains("guide") && linked.opened.isEmpty
      _ = (editor.setSelectedRange(rng(0, 0)), try linked.screen.click(rect.center))
      let (pressedNotes, sameOff) = (
        notesAX.accessibilityPerformPress(), abs(offset - grid.contentView.bounds.minX) < 1
      )
      grid.cells.show(
        MarkdownTable(
          header: richTable.header, rows: [["Context", "No links"]],
          alignments: richTable.alignments), style: MessageTextFixture.style)
      #expect(
        dragOK && pressedNotes && linked.opened == [first.absoluteString, second.absoluteString]
          && sameOff && !notesAX.accessibilityPerformPress() && linked.opened.count == 2)
      try withSlot(MarkdownView(sampleTable(rows: 2)).makeView(), width: 700, height: 400) { win in
        let fields = win.views(MacMarkdownTable.Field.self).sorted {
          ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX)
        }
        try #require(fields.count == 15)
        let code = fields[9].attributedStringValue
        #expect(
          fields.prefix(5).map(\.stringValue) == [
            "Step", "Owner", "Status", "Latency (ms)", "Notes",
          ] && fields.prefix(5).map(\.alignment) == [.left, .center, .left, .right, .left]
            && code.string.hasPrefix("item_0")
            && MessageTextFixture.font(at: 0, in: code)?.has(.monoSpace) == true
            && (5..<fields.count).allSatisfy {
              (fields[$0].frame.minX, fields[$0].alignment) == (
                fields[$0 % 5].frame.minX, fields[$0 % 5].alignment
              )
            })
        let ragged = MarkdownTable(
          header: ["A"], rows: [["1", "2", "3"], []], alignments: [.center])
        win.show(MarkdownTableBlock(table: ragged).makeView(in: .init()))
        try win.expectShows("A", "1", "3")
        win.window.setContentSize(NSSize(width: 320, height: 600))
        let streamView = MarkdownView(sampleTable(rows: 2), isStreaming: true).makeView()
        win.show(streamView)
        let scroll = try win.first(MacMarkdownTable.Scroll.self)
        let toolbar = try win.first(MessageTableControlsView.self)
        let label = try req(
          scroll.cells.subviewsOf(NSTextField.self).first { $0.stringValue == "team-0" })
        scroll.scrollTo(pos(42, 0))
        let scrollOff = scroll.contentView.bounds.minX
        try #require(scrollOff > 0)
        _ = (MarkdownView(sampleTable(rows: 3)).update(streamView, in: .init()), win.settle())
        #expect(
          win.allViews.contains(scroll) && win.allViews.contains(label)
            && win.allViews.contains(toolbar) && toolbar.table?.rows.count == 3
            && scroll.contentView.bounds.minX == scrollOff)
        try win.expectShows("team-2")
        win.show(MessageMarkdown(text: sampleTable(rows: 3)).makeView(in: .init()))
        let inner = try win.first(InnerScrollView.self)
        let innerGrid = try req(inner.documentView)
        inner.scrollTo(pos(48, 0))
        let innerOff = inner.contentView.bounds.origin.x
        try win.click(inner.contentView.convert(pos(innerOff + 16, 15), to: nil))
        #expect(
          innerGrid.frame.width > inner.contentView.bounds.width && innerOff > 0
            && inner.documentView === innerGrid && inner.contentView.bounds.origin.x == innerOff)
      }
    }
  }
#elseif os(iOS)
  @MainActor @Suite("Mobile markdown runs and tables", .serialized)
  struct MobileMarkdownTableTests {
    @Observable fileprivate final class Report {
      var table = MarkdownTable(
        header: (0..<8).map { attr("Column \($0)") },
        rows: [(0..<8).map { attr("Field \($0) " + rep("detail ", 4)) }],
        alignments: [.leading, .center, .trailing])
    }
    private final class Screen: NativeSlot {
      private let observation = NativeObservation()
      init(report: Report, context: NativeViewContext = .init()) {
        super.init(frame: .zero)
        observation.start {
          report.table
        } deliver: { [weak self] table in
          if let self {
            content = MarkdownTableBlock(table: table).makeView(in: context, reusing: content)
          }
        }
      }
      @available(*, unavailable) required init?(coder: NSCoder) { nil }
    }
    @Test func runTapSelectionAndRichTableLinks() async throws {
      let url = try exURL("docs")
      let text = NSMutableAttributedString(
        string: "Read the docs before you start, then come back to this paragraph.",
        attributes: [.font: UIFont.systemFont(ofSize: 17), .foregroundColor: UIColor.label])
      let range = NSRange(try req(text.string.range(of: "docs")), in: text.string)
      text.addAttribute(.link, value: url, range: range)
      let run = MessageTextRun(text: text, topInset: 6, links: [(range: range, url: url)])
      let style = MessageTextRasterStyle(
        codeSurface: UIColor.secondarySystemBackground.cgColor,
        codeHeader: UIColor.tertiarySystemBackground.cgColor, separator: UIColor.separator.cgColor,
        border: UIColor.separator.cgColor, quoteBar: UIColor.systemGray.cgColor,
        link: UIColor.link.cgColor, codeRadius: 6)
      let raster = MessageTextRaster.make(run, width: 280, scale: 3, style: style)
      let view = MessageTextRunView(run: run, raster: raster)
      let runWin = try InProcessWindow(view: view, width: 280, height: raster.size.height)
      defer { runWin.close() }
      var opened: [URL] = []
      view.openURL = { opened.append($0) }
      let area = try req(raster.links.first)
      view.tap(at: pos(area.rect.midX, area.rect.midY + raster.topInset))
      view.beginSelecting(at: pos(12, raster.topInset + 10))
      let live = try req(view.live)
      let selectedRead = Range(live.selectedRange, in: live.text).map { String(live.text[$0]) }
      view.tap(at: pos(1, 1))
      #expect(opened == [area.url] && selectedRead == "Read" && view.live == nil)
      let report = Report()
      var label = attr("First row")
      label.inlinePresentationIntent = .stronglyEmphasized
      let first = try reqURL("https://example.test/first")
      let second = try reqURL("https://example.test/second")
      (report.table.rows[0][0], report.table.rows[0][1]) = (
        label, MarkdownAutolink.link("Read report", to: first)
      )
      var visits: [URL] = []
      let screen = Screen(
        report: report, context: NativeViewContext().setting(\.openURL, { visits.append($0) }))
      let win = try InProcessWindow(view: screen, width: 390, height: 560)
      defer { win.close() }
      await win.settle()
      let grid = try req(win.views(MobileRichTable.self).first)
      let cell = try req(win.views(MobileMarkdownTable.Cell.self).first { $0.text == "First row" })
      #expect(cell.accessibilityActivate())
      let field = try req(win.views(UITextView.self).first { $0.text == "First row" })
      field.selectedRange = rng(0, 5)
      grid.setContentOffset(pos(64, 0), animated: false)
      report.table.rows.append(["New row"])
      await win.settle()
      #expect(
        field.isFirstResponder && win.views(MobileRichTable.self).first === grid
          && win.views(UITextView.self).contains { $0 === field }
          && field.selectedRange == rng(0, 5) && abs(grid.contentOffset.x - 64) < 1
          && win.views(UILabel.self).contains { $0.text == "New row" })
      let scrollGrid = try req(win.views(MobileMarkdownTable.Scroll.self).first)
      let link = try req(
        scrollGrid.subviews.compactMap { $0 as? UILabel }.first { $0.text == "Read report" })
      scrollGrid.scrollRectToVisible(link.frame, animated: false)
      await win.settle()
      #expect(
        link.accessibilityTraits.contains(.link)
          && scrollGrid.openLink(at: pos(link.frame.midX, link.frame.midY))
          && link.accessibilityActivate())
      report.table.rows[0][1] = MarkdownAutolink.link("Read report", to: second)
      await win.settle()
      let key = try req(link.keyCommands?.first { $0.input == "\r" })
      let keyAction = try req(key.action)
      let select = try req(link.accessibilityCustomActions?.first { $0.name == "Select Text" })
      #expect(
        link.becomeFirstResponder()
          && UIApplication.shared.sendAction(keyAction, to: nil, from: key, for: nil)
          && visits == [first, first, second] && select.actionHandler?(select) == true
          && win.views(MessageTextSelectionView.self).first.map {
            ($0.isFirstResponder, $0.copiedText) == (true, "Read report")
          } == true)
    }
  }
#endif
