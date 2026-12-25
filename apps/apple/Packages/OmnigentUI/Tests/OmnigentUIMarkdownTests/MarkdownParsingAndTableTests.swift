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
nonisolated func parseMD(_ src: String) -> [MarkdownBlock] { MarkdownParser.parse(src) }
nonisolated func firstPara(_ src: String) throws -> AttributedString {
  try req(parseMD(src).first.flatMap { if case .paragraph(let txt) = $0 { txt } else { nil } })
}
nonisolated func folder(_ files: Set<String> = [], _ dirs: Set<String> = [], full: Bool = true)
  -> WorkspaceFolderListing
{ .init(files: files, folders: dirs, isComplete: full) }
extension AttributedString {
  nonisolated func str(_ run: Runs.Run) -> String { String(self[run.range].characters) }
}
@Suite("Markdown parsing, paths, links, math, exports & CLI models") @MainActor
struct MarkdownParsingAndModelTests {
  @Test func highlightingCachesSafeURLsPathsAndGeometry() async throws {
    typealias High = CodeHighlighting
    typealias Paths = OmnigentUIComponents.WorkspacePaths
    func tok(_ code: String, _ lang: String? = "swift") -> [(CodeToken, String)] {
      let raw = Array(code.utf16)
      return High.spans(code, language: lang).map {
        ($0.token, String(decoding: raw[$0.range], as: UTF16.self))
      }
    }
    let (pal, src) = (CLIPalette.fallback, "let x = 1 // hi")
    let (hiC, spC) = (CodeHighlightCache(limit: 4), CodeSpanCache(limit: 4))
    let cli = CLICodeHighlightCache(limit: 4).attributed(src, language: "swift", palette: pal)
    let rawSpans: [(CodeToken, Range<Int>)] = [
      (.inserted, 0..<2), (.deleted, 1..<3), (.header, 4..<40),
    ]
    let safe = High.attributed("abcdef", spans: rawSpans.map(CodeSpan.init)) {
      $0 == .inserted ? .green : .blue
    }
    let safePara = try firstPara(
      "[click](javascript:alert(1)) ![pic](https://example.com/p.png) ![](https://example.com/q)")
    let hiQ = parseMD("> 🐚 See **guide** [now](https://example.org). ").first?.highlighting(
      "GUIDE NOW")
    let markedP = try req(
      hiQ.flatMap {
        if case .quote(let kids) = $0, case .paragraph(let txt) = kids.first { txt } else { nil }
      })
    let marked = markedP.runs.filter { $0.backgroundColor != nil }
    let target = WorkspaceFileTarget(path: "src/a b.ts", line: 4, column: 2)
    let parsed = try firstPara(
      "See `src/a.ts:3`, `npm test`, [the doc](docs/x.md) and [`/recheck`](https://example.com).")
    let tagged = parsed.runs.compactMap { run in
      run[WorkspacePathAttribute.self].map { ($0, run[WorkspacePathIsExplicitAttribute.self]) }
    }
    let parses = Mutex(0)
    let previews = WorkspaceMarkdownPreviews(entryLimit: 2, byteLimit: 6) {
      also({ parses.withLock { $0 += 1 } }, parseMD($0))
    }
    for src in ["a", "bb", "a", "ccc", "a"] { _ = await previews.prepare(src) }
    var (content, codeSpan, label) = (attr("🌿\n"), attr("span"), attr("🐚"))
    (codeSpan.inlinePresentationIntent, label[WorkspacePathAttribute.self]) = (.code, "one.md")
    _ = (content.append(codeSpan), content.append(label))
    var linkedStr = attr("Caf\u{00E9} \u{1F600} ")
    var linkPart = attr("one\ntwo")
    (linkPart.link, _) = (URL(string: "https://a.test"), linkedStr.append(linkPart))
    chk(
      tok(src).map(\.0) == [.syntax(.keyword), .syntax(.number), .syntax(.comment)],
      tok("const a = 'b'", "ts title=app.ts").map(\.1) == ["const", "'b'"],
      tok("--- a/x\n+++ b/x\n@@ -1 +1 @@\n-old\n+new", "diff").map(\.0) == [
        .header, .header, .header, .deleted, .inserted,
      ], cli.runs.first { cli.str($0) == "let" }?.foregroundColor == pal.italic.color,
      hiC.attributed("let x", language: "swift", scheme: .light)?.runs.contains {
        $0.foregroundColor != nil
      } == true, spC.spans(src, language: "Swift extra") == High.spans(src, language: "swift"),
      safe.runs.map { safe.str($0) } == ["ab", "cd", "ef"],
      safe.runs.map(\.foregroundColor) == [.green, nil, .blue],
      MarkdownParser.safeURL("https://example.com") != nil,
      ["javascript:alert(1)", "file:///etc/passwd", "data:text/html,x", ""].allSatisfy {
        MarkdownParser.safeURL($0) == nil
      }, ["click", "[Image: pic]", "[Image]"].allSatisfy(String(safePara.characters).contains),
      marked.map { markedP.str($0) }.joined() == "guide now",
      Paths.citation("src/a.ts:12:5") == .init(path: "src/a.ts", line: 12, column: 5),
      Paths.citation("lib.rs#L40C2") == .init(path: "lib.rs", line: 40, column: 2),
      Paths.mayCite("/ws/src/a.ts:3"), !Paths.mayCite("/usr/bin/env python"),
      Paths.resolve("~/ws/a.md", root: "/home/u/ws/", home: "/home/u") == "a.md",
      Paths.resolve("/home/u/ws/../x", root: "/home/u/ws/", home: nil) == nil,
      Paths.linkedPath("src/My%20File.md") == "src/My File.md",
      Paths.linkedPath("file://other.example/etc/hosts") == nil,
      target.url.flatMap(WorkspaceFileTarget.init(url:)) == target,
      tagged.map(\.0) == ["src/a.ts:3", "docs/x.md"], tagged.map(\.1) == [nil, true],
      parses.withLock { $0 } == 4,
      LinkGeometry.spans(in: linkedStr) == [
        .init(paragraph: 0, range: 8..<11), .init(paragraph: 1, range: 0..<3),
      ],
      LinkGeometry.fileCitations(in: content) { $0.inlinePresentationIntent == .code }
        == [.init(span: .init(paragraph: 1, range: 1..<3), path: "one.md")],
      LinkGeometry.linkedPositions(in: [9, 8, 7, 6, 5, 4, 3], links: [4..<8]) == [2..<6])
    try withDefs("message-text") { defs in
      let def = MessageTextSurface(defaults: defs)
      defs.set("textkit", forKey: MessageTextSurface.key)
      chk(def == .raster, MessageTextSurface(defaults: defs) == .textKit)
    }
  }
  @Test func workspaceFileLinksMediaMathAndPRRefs() async throws {
    typealias Target = WorkspaceFileTarget
    func tgt(_ path: String, _ line: Int? = nil) -> Target { .init(path: path, line: line) }
    var (listed, opened, external, reports, calls): ([String], [Target], [URL], [String], Int) = (
      [], [], [], [], 0
    )
    let (owns, cancel) = (Val(true), Val(true))
    let links = WorkspaceFileLinks(
      root: { "/home/u/ws" }, home: { "/home/u" }, canBrowseHost: { owns.value },
      report: { reports.append($0) },
      listFolder: { dir in
        listed.append(dir)
        if dir == "/offline" { throw URLError(.notConnectedToInternet) }
        guard
          let names = ["src": Set(["a.ts", "b.ts"]), "": Set(["README.md", "demo.webm"])][dir]
        else { return folder([], [], full: dir != "/partial") }
        return folder(names, dir.isEmpty ? ["src", "folder.mov"] : [])
      }, videoSource: SampleWorkspaceDataSource(), open: { opened.append($0) })
    let cited = [
      ("src/a.ts:3", false), ("src/missing.ts", false), ("README.md", true), ("src/", true),
      ("demo.webm", true), ("/outside/lost.txt", true), ("/partial/unknown.txt", true),
    ].map { CitedPath(text: $0.0, explicit: $0.1) }
    for _ in 0..<2 { await links.check(cited) }
    var srcAttr = attr("src/a.ts")
    srcAttr[WorkspacePathAttribute.self] = "src/a.ts:9"
    let openAct = links.openURLAction { external.append($0) }
    for url in [
      try req(links.linking(srcAttr).runs.first?.link), try reqURL("https://x.test"),
      try req(links.link(for: cited[5])),
    ] { openAct(url) }
    let cancelLinks = WorkspaceFileLinks(
      root: { "/repo" }, home: { "/home" },
      listFolder: { _ in
        calls += 1
        if cancel.value { throw CancellationError() }
        return folder(["a.txt"])
      }, open: { _ in })
    let txtCited = [CitedPath(text: "src/a.txt", explicit: false)]
    await cancelLinks.check(txtCited)
    cancel.value = false
    await cancelLinks.check(txtCited)
    let videos = ["demo.webm", "folder.mov"].map { MarkdownVideoLink(.workspace($0), title: $0) }
    let mathPara = try firstPara("Area \\(\\pi r^2\\) costs $5 or $6.")
    let prURL = "https://example.com/project/pull/42"
    let scope = ChatPullRequestReferences(workspaceHost: "github.com", links: [(42, prURL)])
    var state = TFix.conv([TFix.answer("answer", "See #42.")])
    state.chatPullRequestReferences = .init(links: [(42, prURL)])
    chk(
      links.target(for: "src/a.ts:3", explicit: false) == tgt("src/a.ts", 3),
      links.target(for: "src/missing.ts", explicit: false) == nil,
      links.target(for: "README.md", explicit: true) == tgt("README.md"),
      links.target(for: "src/", explicit: true) == Target(path: "src", isFolder: true),
      links.copyPath(for: "~/notes.md:1") == "/home/u/notes.md",
      opened == [tgt("src/a.ts", 9)], external.map(\.absoluteString) == ["https://x.test"],
      links.link(for: cited[6]) == nil, reports.count == 1, calls == 2,
      cancelLinks.target(for: "src/a.txt", explicit: false)?.path == "src/a.txt",
      parseMD("![arch](docs/arch.png)") == [.image(source: "docs/arch.png", alt: "arch")],
      MarkdownVideoRow.playable(videos, with: links) == [videos[0]],
      parseMD("$$\nx^2 + 1\n$$") == [.math("x^2 + 1")],
      String(mathPara.characters) == "Area π r² costs $5 or $6.",
      MathText.unicode("\\frac{a+b}{2}") == "(a+b)/2",
      MarkdownAutolink.linking("See https://example.com/a?b=1 and https://.").runs.compactMap(
        \.link
      ).map(\.absoluteString) == ["https://example.com/a?b=1"],
      ChatPullRequestReferences(links: [(42, prURL), (42, "https://example.com/other/pull/42")])
        .resolve("#42") == nil,
      scope.resolve("Fix **#42**, example/app#99, `#42` \\#42")?.spans.map(\.link?.absoluteString)
        == [prURL, "https://github.com/example/app/pull/99"],
      TranscriptLayoutMemo().entries(for: state).first?.decorations["answer"]?.linkedText?.spans
        .count == 1)
  }
  @Test func streamingWarmupExportsAndCLIModels() async throws {
    let reply =
      "# Plan\n**coalesces** `OnceCell` and [link](https://example.com).\n\n- [x] done\n> Quote\n\n```swift\nlet a = 1\n```\n\n| Col | Val |\n| :-- | --: |\n| a | 1 |"
    var (bStream, sStream) = (
      MarkdownStream(convert: MarkdownParser.blocks),
      MarkdownStream(convert: SourceTinting.spans)
    )
    var end = reply.startIndex
    while end < reply.endIndex {
      end = reply.index(end, offsetBy: 11, limitedBy: reply.endIndex) ?? reply.endIndex
      let pfx = String(reply[..<end])
      chk(
        bStream.elements(for: pfx) == parseMD(pfx),
        sStream.elements(for: pfx) == SourceTinting.spans(in: pfx))
    }
    func uniqueReply(_ name: String) -> String { "# \(name) \(UUID())\n\n```swift\nlet v = 1\n```" }
    let (cache, older, live, warmup) = (
      MarkdownCache(limit: 2), uniqueReply("older"), uniqueReply("live"), MarkdownWarmup()
    )
    for idx in 0..<3 { _ = cache.blocks(for: "P \(idx).") }
    var rows = [
      TFix.answer("a1", older), Row(id: "a2", role: .assistant, text: live, isStreaming: true),
    ]
    _ = (warmup.warm(rows), await warmup.settle())
    let warmBefore = MarkdownCache.shared.contains(older) && !MarkdownCache.shared.contains(live)
    rows[1].isStreaming = false
    _ = (warmup.warm(rows), await warmup.settle())
    let table = MarkdownTable(
      header: ["Name", "Note"],
      rows: [["a|b", "says \"hi\", twice"], ["tab\there", "two\nlines"]],
      alignments: [.leading, .trailing])
    let file = try req(
      CLIDiffFile.files(
        in: try req(
          DiffSummary.parse(
            "diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -3,2 +3,2 @@\n keep\n-old\n+new"
          ))
      ).first)
    let finished = epoch(1_000)
    let blocks = CLILayout.blocks(
      TurnLayout.segments(
        TranscriptLayout.items(for: [
          TFix.user("u1", "hi"), TFix.answer("a1", "Got it.", responseID: "r1"),
        ]), isRunning: false), durations: ["r1": 12], timestamps: ["a1": finished],
      isRunning: false, now: finished)
    let pal = CLIPalette(theme: .nord, dark: true, increasedContrast: false)
    let style = CLITextStyle(points: 13, scale: 2, palette: pal)
    let (docCache, keyA) = (
      CLITextDocuments(limit: 8), CLITextKey(spec: .styled("A"), style: style, width: 320)
    )
    let docA = docCache.document(for: keyA, palette: MessageTextFixture.palette)
    let build = CLITextBuilder.build(
      .styled(
        "> Quoted\n\n| Column Alpha | Column Beta |\n| --- | --- |\n| Value 111111 | Value 222222 |"
      ),
      style: style)
    let args = CLIToolArguments("command: echo a\ndescription: Says a\ntwice")
    func entry(_ id: String, _ tool: String, _ args: String, fail: Bool = false) -> ToolEntry {
      .init(
        call: TFix.toolCall(id, title: tool, summary: args),
        result: TFix.toolResult("\(id)-res", callID: id, output: "o", isFailure: fail))
    }
    let explored = CLIExploredLine.lines(
      for: [
        entry("a", "Read", "path: x/a"), entry("b", "Read", "path: x/b"),
        entry("c", "Grep", "path: src\npattern: q"),
      ].map(CLIToolStep.init))
    try withDefs("cli-style") { defs in
      let prefs = TranscriptPreferences(defaults: defs)
      (prefs.style, prefs.fontSize) = (.cli, 15)
      let reloaded = TranscriptPreferences(defaults: defs)
      let canvas = SRGB(hex: 0xFFFFFF)
      chk(
        bStream.closedCount > 3, !cache.contains("P 0."), cache.contains("P 2."), warmBefore,
        MarkdownCache.shared.contains(live),
        MarkdownTableText.markdown(table)
          == "| Name | Note |\n| --- | ---: |\n| a\\|b | says \"hi\", twice |\n| tab\there | two lines |\n",
        MarkdownTableText.csv(table)
          == "Name,Note\na|b,\"says \"\"hi\"\", twice\"\ntab\there,\"two\nlines\"\n",
        CodeFileExtension.for("swift title=a.swift") == "swift",
        (file.path, file.verb, file.added, file.removed) == ("a.txt", "Edited", 1, 1),
        (reloaded.style, reloaded.fontSize) == (.cli, 15),
        SRGB.contrast(SRGB(hex: 0xFFE680).ensuringContrast(4.5, against: [canvas]), canvas) >= 4.5,
        blocks.compactMap { if case .footer(_, let txt) = $0 { txt } else { nil } }
          == ["Worked for 12s \u{2022} \(MessageTimestamp.format(finished, now: finished))"],
        String(
          CLIInline.styled(try firstPara("[A link](https://example.com)"), palette: pal).characters)
          == "A link (https://example.com)",
        docCache.document(for: keyA, palette: MessageTextFixture.palette) === docA,
        !CLITextLayout.layOut(build, width: 140, metrics: style.metrics).overflows.isEmpty,
        CLITextLayout.layOut(build, width: 900, metrics: style.metrics).overflows.isEmpty,
        (args.value(["cmd", "command"]), args.value(["description"])) == (
          "echo a", "Says a\ntwice"
        ),
        CLIToolCall(tool: "shell", arguments: "command: /bin/bash -lc 'git status'")
          == .command("git status"),
        CLIToolCall(tool: "Read", arguments: "file_path: a/b.swift") == .read("a/b.swift"),
        explored.map(\.targets) == [["a", "b"], ["q"]])
    }
  }
}
#if os(macOS)
  @MainActor @Suite("Markdown tables on macOS", .serialized) struct MacMarkdownTableTests {
    private func sampleTable(rows: Int) -> String {
      (["| Step | Owner | Status | Latency | Notes |", "| --- | :---: | --- | ---: | --- |"]
        + (0..<rows).map { "| \($0 + 1) | team-\($0 % 4) | done | \($0 * 37) | `item_\($0)` |" })
        .joined(separator: "\n")
    }
    @Test func expandedTableLinksExportsReuseAndStreaming() async throws {
      let (url, first, second) = try (
        reqURL("https://example.org/guide"), exURL("first"), exURL("second")
      )
      var (guide, cite) = (attr("Read the guide"), attr("Sources/Guide.swift"))
      (guide.link, cite[WorkspacePathAttribute.self]) = (url, "Sources/Guide.swift")
      let table = MarkdownTable(
        header: [attr(rep("Context ", 10)), guide, "File"],
        rows: (0..<6).map { [attr("Row \($0)"), "Portland, OR", $0 == 0 ? cite : "Ready"] },
        alignments: [.leading, .center, .trailing])
      let log = HostLog()
      try await withSlot(
        MarkdownTableBlock(table: table).makeView(
          in: ctx(\.openURL, { log.add($0.absoluteString) })),
        width: 480, height: 280
      ) { win in
        let expand = try win.button("markdown.table.expand")
        try win.click(expand)
        let panel = try req(win.activeWindow as? MacExpandedMarkdownTable)
        let root = try req(panel.contentView)
        let heading = try req(
          win.views(NSTextField.self).first { $0.stringValue == "Read the guide" })
        let copyBtn = try win.button("markdown.table.copy")
        let lnk = try req(axLinks(in: heading).first { $0.accessibilityURL() == url })
        try win.click(axRect(lnk, in: panel, to: root).center)
        try win.choose("Copy as CSV", in: win.openMenu(copyBtn.frameIn(root).center))
        let dest = tempURL(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dest) }
        Side.answer(panel: .OK, panelURL: dest)
        try win.choose(
          "Download CSV",
          in: win.openMenu(try win.button("markdown.table.download").frameIn(root).center))
        let wrote = await win.waitUntil { FileManager.default.fileExists(atPath: dest.path) }
        await win.settleTasks()
        try win.clickButton(id: "markdown.table.done")
        let closedDone = win.activeWindow === win.window
        _ = try (win.click(expand), win.pressEscape())
        win.resize(320, 400)
        let streamView = MarkdownView(sampleTable(rows: 2), isStreaming: true).makeView()
        win.show(streamView)
        let (scroll, toolbar) = try (
          win.first(MacMarkdownTable.Scroll.self), win.first(MessageTableControlsView.self)
        )
        scroll.scrollTo(pos(42, 0))
        let scrollOff = scroll.scrollX
        _ = (MarkdownView(sampleTable(rows: 3)).update(streamView, in: .init()), win.settle())
        chk(
          log.entries == [url.absoluteString], copiedText()?.contains("\"Portland, OR\"") == true,
          wrote, closedDone, win.activeWindow === win.window, win.allViews.contains(scroll),
          toolbar.table?.rows.count == 3, scroll.scrollX == scrollOff)
        try win.expectShows("team-2")
      }
      let cells = MacMarkdownTable.Cells()
      var opened: [URL] = []
      cells.openURL = { opened.append($0) }
      func showLink(_ addr: URL) {
        var cap = attr("Read guide")
        cap.link = addr
        cells.show(
          .init(header: ["Reference"], rows: [[cap]], alignments: [.leading]),
          style: MessageTextFixture.style, deferFields: true)
      }
      showLink(first)
      let field = try cells.firstSubview(NSTextField.self)
      let stale = try req(axLinks(in: field).first)
      showLink(second)
      try withWindow(cells, width: cells.frame.width, height: cells.frame.height) { win in
        let staleOK = !stale.accessibilityPerformPress()
        try win.click(
          axRect(try req(axLinks(in: field).first), in: win.window, to: win.host).center)
        cells.mountFields()
        chk(staleOK, opened == [second], !cells.canRecycle)
      }
      var guideL = attr("guide")
      guideL.link = first
      let richTable = MarkdownTable(
        header: ["Context", "Reference"],
        rows: [[attr(rep("context ", 14)), attr("Read a ") + guideL + "."]],
        alignments: [.leading, .leading])
      let linked = LinkedTextScreen(
        { MarkdownTableBlock(table: richTable, measurement: .init()).makeView(in: $0) }, width: 280)
      defer { linked.screen.close() }
      let cellField = try req(
        linked.screen.first(MacMarkdownTable.Scroll.self).cells.subviewsOf(NSTextField.self).last)
      _ = (cellField.scrollToVisible(cellField.bounds), linked.screen.settle())
      let rect = axRect(
        try req(axLinks(in: cellField).first), in: linked.screen.window, to: linked.screen.host)
      try linked.screen.dragSelection(
        from: pos(rect.minX - 12, rect.midY), to: pos(rect.maxX + 12, rect.midY))
      let editor = try req(cellField.currentEditor() as? NSTextView)
      let sel = try req(Range(editor.selectedRange(), in: editor.string))
      let dragOK = editor.string[sel].contains("guide") && linked.opened.isEmpty
      _ = (editor.setSelectedRange(rng(0, 0)), try linked.screen.click(rect.center))
      chk(dragOK, linked.opened == [first.absoluteString])
    }
  }
#elseif os(iOS)
  @MainActor @Suite("Mobile markdown runs and tables", .serialized) struct MobileMarkdownTableTests
  {
    @Observable fileprivate final class Report {
      var table = MarkdownTable(
        header: (0..<8).map { attr("Column \($0)") },
        rows: [(0..<8).map { attr("Field \($0) " + rep("detail ", 4)) }],
        alignments: [.leading, .center, .trailing])
    }
    private final class Screen: NativeSlot {
      private let obs = NativeObservation()
      init(report: Report, context: Ctx = .init()) {
        super.init(frame: .zero)
        obs.start {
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
        string: "Read the docs before you start.",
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
      let report = Report()
      let (first, second) = try (exURL("first"), exURL("second"))
      (report.table.rows[0][0], report.table.rows[0][1]) = (
        attr("First row"), MarkdownAutolink.link("Read report", to: first)
      )
      var visits: [URL] = []
      let win = try InProcessWindow(
        view: Screen(report: report, context: ctx(\.openURL, { visits.append($0) })), width: 390,
        height: 560)
      defer { win.close() }
      await win.settle()
      let cell = try req(win.views(MobileMarkdownTable.Cell.self).first { $0.text == "First row" })
      chk(
        opened == [area.url], selectedRead == "Read", view.live == nil, cell.accessibilityActivate()
      )
      _ = (report.table.rows.append(["New row"]), await win.settle())
      let scrollGrid = try req(win.views(MobileMarkdownTable.Scroll.self).first)
      let link = try req(
        scrollGrid.subviews.compactMap { $0 as? UILabel }.first { $0.text == "Read report" })
      _ = (scrollGrid.scrollRectToVisible(link.frame, animated: false), await win.settle())
      chk(
        win.views(UILabel.self).contains { $0.text == "New row" },
        scrollGrid.openLink(at: pos(link.frame.midX, link.frame.midY)))
      report.table.rows[0][1] = MarkdownAutolink.link("Read report", to: second)
      await win.settle()
      let select = try req(link.accessibilityCustomActions?.first { $0.name == "Select Text" })
      chk(
        link.accessibilityActivate(), visits == [first, second],
        select.actionHandler?(select) == true,
        win.views(MessageTextSelectionView.self).first?.copiedText == "Read report")
    }
  }
#endif
