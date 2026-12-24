import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentWorkspaceUI
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
#elseif os(iOS)
  import OmnigentViewTesting
  import UIKit
#endif

@MainActor private func sampleUsageSection() -> EventSection {
  EventSection(
    id: "usage", title: "Usage", summary: "",
    details: [
      DetailSection(id: "overview_cost", title: "Session cost", text: "$0.05"),
      DetailSection(id: "overview_models", title: "Cost by model", text: "dear\t$0.05\nfree\t"),
      DetailSection(id: "overview_tokens", title: "Tokens", text: "12400"),
    ])
}

@Suite("Native tool group disclosure across platforms")
@MainActor struct NativeToolGroupCrossPlatformTests {
  @Test func nativeGroupMembersAndDisclosure() throws {
    let start = Date(timeIntervalSince1970: 10)
    var source = [
      TranscriptFixture.user("question"), TranscriptFixture.toolCall("read", title: "Read"),
      TranscriptFixture.toolResult("read-output", callID: "read"),
      TranscriptFixture.toolCall("search", title: "Grep"),
      TranscriptFixture.toolResult("search-output", callID: "search", isFailure: true),
    ]
    for idx in source.indices { source[idx].createdAt = start.addingTimeInterval(Double(idx)) }
    let rows = TranscriptLayoutMemo().tableRows(
      for: TranscriptFixture.conv(source), isCLI: false, offersOlder: false)
    let row = try #require(rows.first { $0.toolGroup != nil })
    var entries = try #require(row.toolGroup).entries
    var opened: [WorkspaceFileTarget] = []
    let env = TranscriptTableEnvironment()
    env.values = NativeViewContext().setting(
      \.workspaceFileLinks,
      WorkspaceFileLinks(
        root: { "/work/sample" }, home: { nil }, listFolder: { _ in .init(files: []) },
        open: { opened.append($0) }))
    let disclosures = TranscriptDisclosures()
    let children = TranscriptToolGroupChildren(
      style: .init(environment: env), disclosures: disclosures)
    #if os(macOS)
      let screen = OffscreenWindow(NSView(), width: 300, height: 360)
      defer { screen.close() }
      children.frame = screen.host.bounds
      screen.host.addSubview(children)
      func tap(_ button: NSButton) { button.performClick(nil) }
    #else
      func tap(_ button: UIButton) { button.sendActions(for: .primaryActionTriggered) }
    #endif
    entries[0].call = TranscriptFixture.toolCall(
      "read", title: "Read",
      details: [
        .init(
          id: "arguments", title: "Arguments",
          text: #"{"file_path":"/work/sample/source.swift"}"#, isCode: true)
      ])
    children.show(entries, group: .init(id: "group", version: 0, width: 300), width: 300)
    let first = try #require(children.cards.first as? TranscriptToolChildCard)
    let height = children.idealHeight
    tap(first.header.fileButton)
    #expect(
      opened == [WorkspaceFileTarget(path: "source.swift")]
        && disclosures.madeChoice("tool-read") == nil)
    tap(first.header.toggle)
    #expect(disclosures.madeChoice("tool-read") == true && children.idealHeight > height)
    let summary = TranscriptToolSummaryCell(
      style: .init(environment: .init()), disclosures: disclosures)
    summary.show(row, version: 0, width: 280)
    let closed = summary.idealHeight
    tap(summary.header.toggle)
    let reused = TranscriptToolSummaryCell(style: summary.style, disclosures: disclosures)
    reused.show(row, version: 0, width: 280)
    #expect(
      disclosures.madeChoice("tools-read") == true && summary.idealHeight > closed
        && reused.idealHeight > closed)
  }
}

#if os(macOS)
  extension OffscreenWindow {
    func visibleTranscriptButton(_ identifier: String) -> NSButton? {
      views(NSButton.self).first {
        $0.accessibilityIdentifier() == identifier && !$0.isHiddenOrHasHiddenAncestor
      }
    }
    fileprivate func railShows(_ text: String) -> Bool {
      guard let surface = views(TurnRailSurface.self).first else { return false }
      return drawnViews.compactMap { $0 as? NSTextField }.contains {
        $0.isDescendant(of: surface) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
          && $0.stringValue.contains(text)
      }
    }
    fileprivate func hoverRail(_ point: CGPoint?) throws {
      let surface = try first(TurnRailSurface.self)
      let loc = point.map {
        surface.convert(
          CGPoint(x: $0.x, y: host.isFlipped ? $0.y : host.bounds.height - $0.y), from: host)
      }
      try surface.hoveredByPointer(loc != nil, at: loc)
      settle()
    }
  }

  let textCellWidth: CGFloat = 900

  @MainActor func withTextTable(
    _ rows: [Row], actions: ConversationActions = .init(),
    environment: @escaping (inout NativeViewContext) -> Void = { _ in },
    _ body: (OffscreenWindow<NSView>, TranscriptTableController) async throws -> Void
  ) async throws {
    let conv = LiveConversation.of(rows)
    try await withTranscript(width: textCellWidth, height: 900, actions: actions) { ctx in
      var vals = ctx
      environment(&vals)
      return TableTranscriptHost(conversation: conv, actions: actions).makeView(in: vals)
    } run: { screen in
      try await letTasksRun(screen, milliseconds: 200)
      try await body(screen, try tableController(of: screen))
    }
  }

  @MainActor func withLiveTable(
    _ conv: LiveConversation, width: CGFloat = textCellWidth, height: CGFloat = 720,
    _ body: (OffscreenWindow<NSView>, TranscriptTableController) async throws -> Void
  ) async throws {
    try await withTranscript(width: width, height: height) {
      TableTranscriptHost(conversation: conv, actions: .init()).makeView(in: $0)
    } run: { screen in
      try await letTasksRun(screen, milliseconds: 150)
      try await body(screen, try tableController(of: screen))
    }
  }
  @MainActor func tableController(of screen: OffscreenWindow<NSView>) throws
    -> TranscriptTableController
  {
    let table = try #require(
      TranscriptScrollDriver(screen: screen).scrollView?.documentView as? NSTableView)
    return try #require(table.delegate as? TranscriptTableController)
  }
  @MainActor func textCell(_ id: String, in screen: OffscreenWindow<NSView>) throws
    -> TranscriptTableTextCell
  { try tableController(of: screen).cell(id, as: TranscriptTableTextCell.self) }
  @MainActor func textCellStyle(_ transform: (inout NativeViewContext) -> Void = { _ in })
    -> TranscriptTableTextStyle
  {
    let env = TranscriptTableEnvironment()
    var vals = NativeViewContext()
    transform(&vals)
    env.values = vals
    let style = TranscriptTableTextStyle(environment: env)
    style.refresh()
    return style
  }
  @MainActor func textCellRow(_ msg: Row) -> TranscriptTableRow {
    TranscriptTableRow(
      .segment(
        .init(
          segment: .item(.message(msg)), decorations: [msg.id: MessageDecoration()], duration: nil))
    )
  }
  @MainActor func detailSection(_ id: String, _ text: String, isCode: Bool = false) -> DetailSection
  { DetailSection(id: id, title: id.capitalized, text: text, isCode: isCode) }

  @Suite("Transcript table text cells, recycling and streaming", .serialized)
  @MainActor struct TranscriptTableTextCellTests {
    private typealias Fix = TranscriptFixture
    init() { SystemSideEffects.reset() }
    private func streamingAnswer(_ text: String, id: String = "a-stream") -> Row {
      var ans = Fix.answer(id, text, responseID: "r-stream")
      ans.isStreaming = true
      return ans
    }

    @Test func rasterCellKindsPrewarmAndPool() async throws {
      let style = textCellStyle()
      style.surface = .raster
      style.setScale(2)
      let answer = textCellRow(Fix.answer("a-drawn", "Drawn.\n\n- one\n- two"))
      let msg = try #require(TranscriptTableTextMessage.make(answer, ramp: style.ramp))
      let run = try #require(msg.runs.first)
      let doc = MessageTextBlocksView.document(
        source: MessageTextSource(text: msg.markdown, piece: run.id), blocks: run.blocks,
        linked: [], style: try #require(style.style), links: nil)
      let width = TranscriptTableTextMetrics(
        width: textCellWidth, layoutWidth: .regular, maxWidth: Theme.transcriptWidth
      ).columnWidth
      let drawn = MessageTextRaster.make(
        doc.run, width: width, scale: 2, style: try #require(style.rasterStyle))
      MessageTextRasters.shared.store(
        drawn, for: MessageTextRasterKey(document: doc.serial, width: width, scale: 2))
      let cell = TranscriptTableTextCell(style: style)
      cell.show(answer, version: 0, width: textCellWidth)
      guard case .raster(let view)? = cell.runs.first else {
        Issue.record("expected raster run")
        return
      }
      let firstRaster = cell.texts.isEmpty && view.raster === drawn
      cell.releaseBitmaps()
      let released = view.isReleased
      cell.show(answer, version: 0, width: textCellWidth)
      var reusedRaster = false
      if case .raster(let shown)? = cell.runs.first {
        reusedRaster = shown === view && shown.raster === drawn
      }
      #expect(firstRaster && released && reusedRaster)
      var queued = Fix.user("queued", "Follow up")
      queued.awaitingAgentSince = Date()
      try await withTextTable([
        Fix.user("u1", "Short?"), Fix.answer("a1", "Yes.\n\n- one\n- two", responseID: "r1"),
        Fix.answer("a-d", "Before\n\n```mermaid\ngraph TD\n  A --> B\n```", responseID: "rd"),
        streamingAnswer("Live", id: "a-live"), queued,
      ]) { _, ctrl in
        for (id, kind) in [
          ("u1", TranscriptTableCellKind.text(.userMessage)), ("a1", .text(.answer)),
          ("a-d", .text(.answer)), ("a-live", .text(.answer)), ("queued", .text(.userMessage)),
          (TranscriptTableRow.footerID, .native(.footer)),
        ] {
          let idx = try #require(ctrl.model.index(of: id))
          let realized = try #require(ctrl.realizedCell(at: idx))
          #expect(
            ctrl.cellKind(at: idx) == kind && realized.kind == kind
              && ctrl.model.height(at: idx) == realized.idealHeight)
        }
      }
      let prewarm = MessageTextPrewarm(limit: 3)
      prewarm.focus(at: 100, direction: 1)
      prewarm.prioritize(["a", "b", "c"], at: [400, 150, 60])
      let firstOrder = prewarm.pendingTexts
      prewarm.focus(at: 500, direction: -1)
      prewarm.prioritize(["d"], at: [450])
      var pool = TranscriptTableCellPool()
      let pooled = TranscriptTableTextCell(style: textCellStyle())
      pooled.show(textCellRow(Fix.answer("a1")), version: 0, width: textCellWidth)
      pool.park(pooled)
      #expect(
        firstOrder == ["b", "c", "a"] && prewarm.pendingTexts == ["d", "b", "c"]
          && pool.take(id: "a1", kind: .text(.answer)) === pooled)
      pool.park(pooled)
      #expect(
        pool.take(id: "a1", kind: .hosted(.answer)) == nil
          && pool.take(id: "a2", kind: .text(.answer)) === pooled
          && pool.take(id: "a3", kind: .text(.userMessage)) == nil)
      try await withLiveTable(LiveConversation.of(Fix.turns(30)), height: 500) { win, ctrl in
        let driver = TranscriptScrollDriver(screen: win)
        let top = driver.offset
        let viewport = try #require(driver.scrollView).contentView.bounds.height
        driver.move(to: top - 200)
        let reach = viewport * (TranscriptTableController.lookahead + 2)
        let ahead = ctrl.tableView.rows(
          in: NSRect(x: 0, y: top - 200 - reach, width: 10, height: reach))
        let answers = (ahead.location..<(ahead.location + ahead.length)).filter {
          ctrl.model.rows[$0].kind == .answer
        }
        let returning = ctrl.model.rows[try #require(answers.last)].id
        #expect(
          answers.count >= 2
            && answers.allSatisfy { ctrl.prewarmed[ctrl.model.rows[$0].id] != nil })
        driver.move(to: max(0, top - reach * 2))
        #expect(ctrl.prewarmed[returning] == nil)
        driver.move(to: top)
        driver.move(to: top - 200)
        #expect(ctrl.prewarmed[returning] != nil)
      }
    }

    @Test func gridsOverflowAndCodeScroll() throws {
      let style = textCellStyle()
      func prepare(_ rows: String) throws -> Bool {
        let row = textCellRow(Fix.answer("a", "| Name | Value |\n| --- | --- |\n" + rows))
        return TranscriptTableGridView.prepare(
          try #require(TranscriptTableTextMessage.make(row, ramp: style.ramp)), style: style,
          width: textCellWidth)
      }
      #expect(try prepare("| [Guide](https://example.com/guide) | 1 |") == true)
      let prepared = try #require(style.spareGrid)
      let rejected = try prepare(String(repeating: "| Label | 2 |\n", count: 30))
      #expect(!rejected && style.spareGrid === prepared)
      let rasterStyle = textCellStyle()
      rasterStyle.surface = .raster
      rasterStyle.setScale(2)
      let tableDoc = MessageTextFixture.document(
        "| Name | Date | Total |\n|---|---|---|\n| A | B | C |")
      let key = MessageTextRasterKey(document: tableDoc.serial, width: 80, scale: 2)
      let drawn = MessageTextRaster.make(
        tableDoc.run, width: 80, scale: 2, style: try #require(rasterStyle.rasterStyle))
      try #require(drawn.overflows)
      MessageTextRasters.shared.store(drawn, for: key)
      let overflowRun = TranscriptTableTextCell(style: rasterStyle).makeRun(
        tableDoc, raster: rasterStyle.raster(for: tableDoc, width: 80), width: 80)
      defer { overflowRun.release() }
      if case .live = overflowRun {} else { Issue.record("Expected live scrollable table") }
      let cell = TranscriptTableTextCell(style: style)
      let wide = String(repeating: "description ", count: 8)
      let source = "| Summary | Notes |\n| --- | --- |\n| \(wide) | \(wide) |"
      let firstRow = textCellRow(Fix.answer("first", source))
      cell.show(firstRow, version: 0, width: 340)
      let block = try #require(cell.runs.first?.view as? TranscriptTableGridView)
      block.grid.scrollTo(CGPoint(x: 85, y: 0))
      cell.show(firstRow, version: 1, width: 350)
      let keptScroll = block.grid.contentView.bounds.minX > 0
      cell.show(textCellRow(Fix.answer("second", source)), version: 1, width: 350)
      let recycled = try #require(cell.runs.first?.view as? TranscriptTableGridView)
      let spareCell = TranscriptTableTextCell(style: style)
      let otherCell = TranscriptTableTextCell(style: style)
      let small = "| Name | Value |\n| --- | --- |\n| Before | 1 |"
      spareCell.show(textCellRow(Fix.answer("g1", small)), version: 0, width: 340)
      let grid = try #require(spareCell.runs.first?.view as? TranscriptTableGridView)
      spareCell.releaseContent()
      let parkedGrid = style.spareGrid === grid
      otherCell.show(
        textCellRow(Fix.answer("g2", small.replacingOccurrences(of: "Before", with: "After"))),
        version: 0, width: 340)
      let reusedGrid = otherCell.runs.first?.view === grid
      grid.grid.cells.mountFields()
      otherCell.releaseContent()
      let codeCell = TranscriptTableTextCell(style: rasterStyle)
      let codeRow = textCellRow(Fix.answer("code", "```swift\nlet value = 25\n```"))
      codeCell.show(codeRow, version: 0, width: textCellWidth)
      guard case .raster(let drawnCode)? = codeCell.runs.first else {
        Issue.record("Expected drawn code")
        return
      }
      let codeBlock = try #require(drawnCode.document.run.chrome.keys.first)
      codeCell.showLive(drawnCode.document, block: codeBlock, wraps: false)
      let live = try #require(codeCell.texts.first)
      codeCell.releaseContent()
      codeCell.show(codeRow, version: 0, width: textCellWidth)
      let header = live.chromeViews[codeBlock] as? MessageCodeHeaderView
      #expect(
        style.spareGrid == nil && MessageTextRasters.shared.raster(for: key) === drawn && keptScroll
          && recycled.grid.contentView.bounds.minX == 0 && parkedGrid && reusedGrid
          && codeCell.texts.first === live && header?.wrapsLines == false)
    }

    @Test func lazyEnvironmentStreamingSelectionAndTransitions() async throws {
      try await withSlot(width: textCellWidth, height: 240) { win in
        for figure in [
          MarkdownBlock.math("x"), .code(language: "mermaid", code: "graph TD\nA --> B"),
        ] {
          let (relay, env) = (TranscriptEnvironmentRelay(), TranscriptTableEnvironment())
          _ = relay.publish(ConversationActions())
          var vals = NativeViewContext().setting(\.markdownBlockIsOpen, true)
          env.values = relay.context(in: vals)
          let view = TranscriptTableBlockView.make(environment: env)
          win.show(view)
          view.show(figure, piece: 0, width: textCellWidth)
          let piece = try view.firstSubview(TranscriptPieceSlot.self)
          let orig = try #require(piece.content as? RichBlockContent)
          env.values = relay.context(in: vals)
          await win.settleTasks()
          let kept = piece.content === orig
          vals.isDark = true
          env.values = relay.context(in: vals)
          let refreshed = await win.waitUntil { piece.content !== orig }
          #expect(kept && refreshed)
        }
        let (relay, env) = (TranscriptEnvironmentRelay(), TranscriptTableEnvironment())
        var urls: [String] = []
        _ = relay.publish(ConversationActions(openURL: { _ in urls.append("old") }))
        var vals = NativeViewContext().setting(\.transcriptFocus, TranscriptFocus())
        env.values = relay.context(in: vals)
        let fitted = TranscriptTableFittedCell(environment: env)
        fitted.show(
          textCellRow(Row(id: "e", role: .assistant, text: "Earlier")), version: 1,
          width: textCellWidth)
        let col = try #require(
          try fitted.firstSubview(TranscriptPieceSlot.self).content as? TranscriptRowColumn)
        let origCol = try #require(col.content)
        win.show(NSView())
        vals.isDark = true
        env.values = relay.context(in: vals)
        await win.settleTasks()
        let keptOffscreen = col.content === origCol
        win.show(fitted)
        let darkRebuilt = await win.waitUntil { col.context.isDark && col.content !== origCol }
        let mounted = try #require(col.content)
        _ = relay.publish(ConversationActions(openURL: { urls.append($0.absoluteString) }))
        env.values = relay.context(in: vals)
        await win.settleTasks()
        let url = try reqURL("https://example.test/article")
        col.context.openURL(url)
        #expect(
          keptOffscreen && darkRebuilt && col.content === mounted && urls == [url.absoluteString])
      }
      let style = textCellStyle()
      (style.surface, _) = (.raster, style.setScale(2))
      let (cell, selected) = (
        TranscriptTableTextCell(style: style), NSRange(location: 2, length: 4)
      )
      cell.show(
        textCellRow(streamingAnswer("Stable.\n\nStreaming selection")), version: 0,
        width: textCellWidth)
      let view = try #require(cell.texts.first)
      view.textView.setSelectedRange(selected)
      cell.show(
        textCellRow(streamingAnswer("Stable.\n\nStreaming selection grows.")), version: 1,
        width: textCellWidth)
      let keptLive = cell.texts.first === view && view.textView.selectedRange() == selected
      var settledRow = streamingAnswer("Stable.\n\nStreaming selection grows.")
      settledRow.isStreaming = false
      cell.show(textCellRow(settledRow), version: 2, width: textCellWidth)
      let keptSettled =
        cell.texts.first === view && !view.isStreaming && view.textView.selectedRange() == selected
      cell.show(
        textCellRow(streamingAnswer("Other", id: "a-other")), version: 0, width: textCellWidth)
      #expect(
        keptLive && keptSettled && cell.texts.first !== view
          && cell.texts.first?.textView.selectedRange().length == 0)
      let conv = LiveConversation.of([streamingAnswer("")])
      try await withLiveTable(conv, width: 520, height: 820) { screen, ctrl in
        let emptyRuns = try textCell("a-stream", in: screen).runs.isEmpty
        @MainActor func setRow(_ row: Row) async throws {
          conv.state.rows = [row]
          conv.state.revision += 1
          try await letTasksRun(screen)
        }
        for (text, kind) in [
          ("Sending text", TranscriptTableCellKind.text(.answer)),
          ("Sending text\n\n```mermaid\ngraph TD\nA --> B\n```", .hosted(.answer)),
          ("Build results", .text(.answer)),
        ] {
          try await setRow(streamingAnswer(text))
          let idx = try #require(ctrl.model.index(of: "a-stream"))
          let realized = try #require(ctrl.realizedCell(at: idx))
          #expect(realized.kind == kind && ctrl.model.height(at: idx) == realized.idealHeight)
        }
        let introView = try #require(try textCell("a-stream", in: screen).texts.first)
        introView.textView.setSelectedRange(NSRange(location: 0, length: 5))
        let prefix =
          "Build results\n\n| \(String(repeating: "Wide heading ", count: 8)) | Second |\n| --- | --- |\n| item | one |"
        try await setRow(streamingAnswer(prefix))
        let grid = try #require(
          try textCell("a-stream", in: screen).runs.compactMap {
            $0.view as? TranscriptTableGridView
          }.first)
        grid.grid.scrollTo(CGPoint(x: 48, y: 0))
        let offset = grid.grid.contentView.bounds.minX
        var finalRow = streamingAnswer(prefix + "\n| second | two |\n\nNotes follow.")
        finalRow.isStreaming = false
        try await setRow(finalRow)
        let finalCell = try textCell("a-stream", in: screen)
        #expect(
          emptyRuns && offset > 0 && finalCell.runs[1].view === grid
            && grid.grid.contentView.bounds.minX == offset && finalCell.texts.first === introView
            && introView.textView.selectedRange() == NSRange(location: 0, length: 5))
      }
    }
  }

  @Suite("Transcript settings, session overview and turn rail", .serialized)
  @MainActor struct TranscriptSettingsOverviewAndRailTests {
    private final class RailHost: NativeLayoutView {
      private let observation = NativeObservation()
      private let surface = TurnRailSurface(frame: .zero)
      private var railHeight: CGFloat = 0
      init(
        name: EditedValue<String>, model: TurnRailModel, log: HostLog,
        older: @escaping @MainActor () -> Void
      ) {
        super.init(frame: .zero)
        addSubview(surface)
        observation.start {
          name.value
        } deliver: { [weak self] current in
          guard let self else { return }
          let rail = TurnRail(
            model: model, jump: { log.add("\(current) \($0)") }, preview: { "Reply to " + $0 },
            loadOlder: older)
          railHeight = rail.height
          surface.show(rail, environment: NativeViewContext(view: self))
          requestLayout()
        }
      }
      @available(*, unavailable) required init?(coder: NSCoder) { nil }
      override func arrange(in rect: CGRect) {
        surface.place(in: CGRect(x: 0, y: 0, width: rect.width, height: railHeight))
      }
    }

    @Test func transcriptSettingsAndConversationScreen() throws {
      let style = NativeValue.local("cli")
      let prefs = TranscriptPreferences(defaults: try makeScratchDefaults("transcript-settings"))
      prefs.style = .chat
      var context = NativeViewContext().setting(\.windowTranscriptStyle, style)
      context.transcriptAppearance(from: prefs)
      let cliOn = context.transcriptAppearance.isCLI && context.transcriptWindow?.style == .cli
      style.value = ""
      context.transcriptAppearance(from: prefs)
      var stored = ""
      let (store, menu) = (TranscriptWindowStyleStore(), NSMenu())
      store.storage = NativeValue(get: { stored }, set: { stored = $0 })
      MacTabMenu.append(
        transcriptTitleMenuItems(
          TranscriptTitleMenu(
            window: TranscriptWindowControls(style: .chat, preferences: prefs, window: store),
            openAppearance: nil)), to: menu)
      try #require(menu.titles == ["Use CLI Style"])
      menu.performActionForItem(at: 0)
      let errDefaults = try makeScratchDefaults("transcript-err")
      errDefaults.set("invalid-style", forKey: TranscriptPreferences.styleKey)
      let errPrefs = TranscriptPreferences(defaults: errDefaults)
      #expect(
        cliOn && !context.transcriptAppearance.isCLI && context.transcriptWindow?.style == .chat
          && stored == TranscriptStyle.cli.rawValue && prefs.style == .chat
          && errPrefs.readErrors.count == 1)
      let (section, log) = (TranscriptSettingsSection(preferences: errPrefs), HostLog())
      let sectionView = section.makeView(in: .init())
      var state = PreviewData.conversation
      state.terminal = .ready
      let draft = ComposerDraft(.local("Follow up"))
      let mode = NativeValue.local(SessionViewMode.chat)
      var (composer, actions) = (ComposerViewState(), ComposerActions(send: log.tap("send")))
      func makeScreen() -> ConversationScreen {
        ConversationScreen(
          state: state, composer: composer, draft: draft, showsInspector: .constant(false),
          mode: mode, actions: .init(), composerActions: actions,
          updateTerminal: { _, _ in log.add("update-terminal") },
          terminal: { _ in
            log.add("make-terminal")
            return NSTextField(labelWithString: "Live terminal")
          })
      }
      try withSlot(sectionView, width: 720, height: 520) { win in
        try win.expectShows(
          "Text size", "Chat shows your messages in bubbles on the right.",
          errPrefs.readErrors[0].description)
        let picker = try win.view(NSSegmentedControl.self, id: "settings.transcript-style")
        picker.selectedSegment = 1
        _ = picker.sendAction(picker.action, to: picker.target)
        section.update(sectionView, in: .init())
        win.settle()
        try win.expectShows("CLI font size", "CLI shows the conversation like a terminal.")
        let view = makeScreen().makeView()
        win.show(view)
        #expect(errPrefs.style == .cli && log.entries.isEmpty)
        @MainActor func sync(_ next: SessionViewMode? = nil) {
          if let next { mode.value = next }
          makeScreen().update(view, in: .init())
          win.settle()
        }
        sync(.terminal)
        try win.expectShows("Live terminal")
        sync()
        #expect(log.take() == ["make-terminal", "update-terminal"])
        sync(.chat)
        try win.expectShows(hidden: ["Live terminal"])
      }
      makeScreen().sendCommand()
      composer.queue = [QueuedMessage(id: "q1", text: "Queued")]
      composer.submitWithCommandReturn = false
      actions.extras.queueDraft = log.tap("queue-draft")
      actions.extras.history.sendAllQueued = log.tap("send-all")
      makeScreen().sendCommand()
      var summary = try #require(PreviewData.sessions.first)
      summary.isArchived = false
      state.summary = summary
      state.header.settings?.parentId = nil
      state.header.settings?.sideChatSourceId = nil
      var extras = ConversationExtras()
      extras.sessionActions.addNestedAgent = { log.add("nested:\($0.id)") }
      func chrome(_ state: ConversationViewState, shared: Bool = false) -> SessionChrome {
        var extra = extras
        extra.menuContext.isShared = shared
        return SessionChrome(
          state: state, extras: extra, actions: .init(), mode: .constant(.chat),
          showsInspector: .constant(false), inspectorTab: .constant(.files), fork: .constant(nil))
      }
      let addNested = try #require(chrome(state).addNestedAgentCommand)
      addNested()
      var (archived, child) = (state, state)
      archived.summary?.isArchived = true
      child.header.settings?.parentId = "parent-1"
      #expect(
        log.take() == ["send", "queue-draft", "send-all", "nested:\(summary.id)"]
          && chrome(state, shared: true).addNestedAgentCommand == nil
          && chrome(archived).addNestedAgentCommand == nil
          && chrome(child).addNestedAgentCommand == nil)
    }

    @Test func sessionOverviewAndCostChip() async throws {
      let native = SessionOverviewListView(frame: .zero)
      var state = PreviewData.conversation
      state.sections = [sampleUsageSection()]
      #expect(SessionCostChip(state: state, costs: nil).makeView(in: .init()).isHidden)
      let docked = NativeValue.local(false)
      let chipSlot = LiveSlot<NativeValue<Bool>?>(nil) { dockBinding, ctx in
        SessionCostChip(state: state, costs: nil, docked: dockBinding)
          .makeView(in: ctx.setting(\.offersSessionOverview, true))
      }
      try await withSlot(native, width: 300, height: 240) { win in
        var rows = (0..<90).map {
          SessionOverviewRow(id: .agent("child-\($0)"), title: "Agent \($0)", value: "$0.01")
        }
        native.show(rows, environment: .init())
        win.settle()
        let scroll = try #require(native.list.scrollView)
        let (table, clip) = (native.list.tableView, scroll.contentView)
        scroll.scrollTo(CGPoint(x: 0, y: table.rect(ofRow: 40).minY + 5))
        win.settle()
        let cell = try #require(table.view(atColumn: 0, row: 40, makeIfNecessary: true))
        rows[40].value = "~$0.05"
        native.show(rows, environment: .init())
        #expect(
          table.view(atColumn: 0, row: 40, makeIfNecessary: false) === cell
            && cell.accessibilityValue() as? String == "Estimated cost ~$0.05")
        rows.insert(SessionOverviewRow(id: .tokens, title: "Tokens", value: "42"), at: 0)
        native.show(rows, environment: .init())
        win.settle()
        #expect(abs(clip.bounds.minY - table.rect(ofRow: 41).minY - 5) < 1)
        win.window.setContentSize(NSSize(width: 200, height: 60))
        win.show(chipSlot)
        try win.clickControl(at: 0)
        await win.settleTasks()
        let popTable = try #require(
          win.popoverViews.compactMap { $0 as? NSTableView }.first {
            $0.accessibilityIdentifier() == "session-overview-table"
          })
        #expect(popTable.numberOfRows == 4)
        chipSlot.show(docked, on: win)
        try win.clickControl(at: 0)
        #expect(docked.value && win.popoverViews.isEmpty)
        try win.clickControl(at: 0)
        #expect(!docked.value)
        try await withScratchDefaults("overview") { defaults in
          let wideSlot = LiveSlot(false) { inspector, _ in
            let chrome = SessionChrome(
              state: PreviewData.conversation, extras: .init(), actions: .init(),
              mode: .constant(.chat), showsInspector: .constant(inspector),
              inspectorTab: .constant(.files), fork: .constant(nil))
            let sidebar = WindowSidebarVisibility(defaults: defaults)
            sidebar.restore(isHidden: true)
            let ctx = NativeViewContext().setting(\.offersSessionOverview, true)
              .setting(\.settingsDefaults, defaults).setting(\.windowSidebarVisibility, sidebar)
            return AppShell(
              sidebar: SidebarViewState(list: SessionListViewState(sessions: [])),
              selection: .constant(.session(chrome.state.header.id)), searchText: .constant(""),
              actions: SidebarActions(sessions: SessionListActions())
            ) { _, inner in
              let view = SessionChromeView(content: NSView())
              view.update(chrome, in: inner)
              return view
            }.makeView(in: ctx)
          }
          win.window.setContentSize(NSSize(width: 1_280, height: 540))
          await win.showAsync(wideSlot)
          try win.expectShows("Session overview")
          await wideSlot.showAsync(true, on: win)
          try win.expectShows(hidden: ["Session overview"])
        }
      }
    }

    @Test func turnRailInteractions() async throws {
      func tick(_ idx: Int) -> CGPoint {
        CGPoint(
          x: Theme.Spacing.small + 8, y: TurnRail.fade + (CGFloat(idx) + 0.5) * TurnRail.pitch)
      }
      func makeTurns(_ range: Range<Int>) -> [TranscriptTurn] {
        range.map { TranscriptTurn(id: "u\($0)", text: "Turn \($0)") }
      }
      let (name, log) = (EditedValue("first"), HostLog())
      var olderLoads = 0
      let model = TurnRailModel()
      model.setTurns([
        .init(id: "u1", text: "Fix the bug"), .init(id: "u2", text: "And add tests"),
        .init(id: "u3", text: "Ship it"),
      ])
      try await withSlot(
        RailHost(name: name, model: model, log: log, older: { olderLoads += 1 }), width: 400,
        height: 300
      ) { win in
        try win.click(tick(1))
        name.value = "second"
        try await letTasksRun(win)
        try win.click(tick(2))
        #expect(log.take() == ["first u2", "second u3"])
        name.value = "first"
        olderLoads = 0
        model.setTurns(makeTurns(0..<80))
        try await letTasksRun(win)
        let railScroll = try win.first(TurnRailMacScroll.self)
        @MainActor func scrollTo(_ offset: CGFloat) {
          railScroll.scrollTo(NSPoint(x: 0, y: offset))
          win.settle()
        }
        scrollTo(200)
        scrollTo(0)
        #expect(olderLoads == 0)
        scrollTo(200)
        win.liveScroll(railScroll, began: true)
        scrollTo(0)
        win.liveScroll(railScroll, began: false)
        try win.hoverRail(tick(2))
        #expect(olderLoads > 0 && win.railShows("Turn 2") && win.railShows("Reply to u2"))
        railScroll.scrollTo(NSPoint(x: 0, y: 10 * TurnRail.pitch))
        try await letTasksRun(win)
        #expect(win.railShows("Turn 12") && !win.railShows("Turn 2"))
        try win.hoverRail(nil)
        #expect(!win.railShows("Turn 12"))
        win.window.setContentSize(NSSize(width: 400, height: 400))
        model.setTurns(makeTurns(0..<512))
        model.setActive("u256")
        win.settle()
        let tickButtons = {
          win.views(NSButton.self).filter {
            $0.accessibilityIdentifier().hasPrefix("turn-rail-tick-")
          }
        }
        let focused = try #require(
          tickButtons().first { $0.accessibilityIdentifier() == "turn-rail-tick-u256" })
        #expect(win.window.makeFirstResponder(focused) == true)
        let localFrame = focused.frame
        model.setTurns(makeTurns(-50..<0) + model.turns)
        win.settle()
        try win.press(keyCode: 49, characters: " ")
        #expect(
          tickButtons().count < 150 && focused.frame == localFrame && log.take() == ["first u256"])
      }
      let (hideModel, turns) = (TurnRailModel(), makeTurns(0..<4))
      let nav = MacTranscriptNavigation.Buttons(frame: CGRect(x: 0, y: 0, width: 540, height: 320))
      let surface = nav.turns
      let rail = TurnRail(model: hideModel, jump: { _ in }, preview: { $0 }, loadOlder: {})
      var env = NativeViewContext().setting(\.layoutWidth, .regular)
      surface.mount(rail, in: nav, environment: env)
      hideModel.setTurns(turns)
      let mountedScroll = try surface.firstSubview(TurnRailMacScroll.self)
      #expect(surface.hitTest(CGPoint(x: 200, y: mountedScroll.frame.midY)) == nil)
      hideModel.setTurns([turns[0]])
      #expect(surface.isHidden && surface.subviews.isEmpty)
      hideModel.setTurns(turns)
      #expect(!surface.isHidden && surface.subviews.count == 1)
      env.layoutWidth = .compact
      surface.mount(rail, in: nav, environment: env)
      #expect(hideModel.surface == nil && surface.isHidden && surface.subviews.isEmpty)
    }
  }
#elseif os(iOS)
  @Suite("Mobile session overview and turn rail", .serialized)
  @MainActor struct MobileOverviewAndTurnRailTests {
    @Test func mobileOverviewCostsAndTurnRail() async throws {
      var rows =
        [
          SessionOverviewRow(id: .cost, title: "Session cost", value: "$12"),
          SessionOverviewRow(id: .agents, title: "Sub-agents"),
        ]
        + (0..<100).map {
          SessionOverviewRow(id: .agent("child-\($0)"), title: "Agent \($0)", value: "~$0.10")
        }
      let host = MobileSessionOverviewTable(rows: rows).makeView()
      let screen = try InProcessWindow(view: host, width: 300, height: 360)
      defer { screen.close() }
      await screen.settle()
      let table = try #require(screen.views(UITableView.self).first)
      let target = IndexPath(row: 60, section: 1)
      table.setContentOffset(
        CGPoint(x: 0, y: table.rectForRow(at: target).minY + 3), animated: false)
      await screen.settle()
      let (cell, parked) = (try #require(table.cellForRow(at: target)), table.contentOffset.y)
      rows[62].value = "$0.28"
      host.apply(MobileSessionOverviewTable(rows: rows), in: .init())
      await screen.settle()
      let updatedOK =
        table.cellForRow(at: target) === cell && cell.accessibilityValue == "Cost $0.28"
        && abs(table.contentOffset.y - parked) < 1
      rows.insert(.init(id: .model("example"), title: "Example model", value: "$0.15"), at: 1)
      host.apply(MobileSessionOverviewTable(rows: rows), in: .init())
      await screen.settle()
      #expect(updatedOK && abs(table.rectForRow(at: target).minY + 3 - table.contentOffset.y) < 2)
      var state = PreviewData.conversation
      state.sections = [
        sampleUsageSection(),
        EventSection(id: "child-1", title: "Sub-agent", summary: "", sessionId: "child-session"),
      ]
      for (source, check): (AgentCostSource, (UITableView) -> Bool) in [
        (
          AgentCostSource { .success(["child-session": "~$0.04"]) },
          {
            $0.cellForRow(at: IndexPath(row: 0, section: 1))?.accessibilityValue
              == "Estimated cost ~$0.04"
          }
        ),
        (
          AgentCostSource { .failure(LogReadFailure(message: "Timeout")) },
          { $0.numberOfRows(inSection: 1) == 2 }
        ),
      ] {
        let win = try InProcessWindow(
          view: SessionOverviewView(state: state, costs: source, close: {}).makeView(in: .init()),
          width: 320, height: 420)
        defer { win.close() }
        await win.settle(.milliseconds(200))
        let table = try #require(win.views(UITableView.self).first)
        #expect(check(table))
      }
      let parent = UIView(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
      let (surface, model) = (TurnRailSurface(frame: .zero), TurnRailModel())
      let source = TurnRail(model: model, jump: { _ in }, preview: { $0 }, loadOlder: {})
      var env = NativeViewContext().setting(\.layoutWidth, .regular)
      surface.mount(source, in: parent, environment: env)
      model.setTurns((0..<10).map { TranscriptTurn(id: String($0), text: "Turn \($0)") })
      let hitOK =
        surface.point(inside: CGPoint(x: 8, y: 200), with: nil)
        && !surface.point(inside: CGPoint(x: 80, y: 200), with: nil)
      env.layoutWidth = .compact
      surface.mount(source, in: parent, environment: env)
      let scroll = TurnRailMobileScroll()
      let win = try InProcessWindow(view: scroll, width: TurnRail.width, height: 288)
      defer { win.close() }
      let doc = try #require(win.views(TurnRailMobileTicks.self).first)
      var jumps: [String] = []
      func show(_ turns: [TranscriptTurn], active: String) {
        let railModel = TurnRailModel()
        railModel.setTurns(turns)
        scroll.show(
          TurnRailContent(
            turns: railModel.turns, indices: railModel.indices, activeID: active, hoveredID: nil,
            jump: { jumps.append($0) }, offsetChanged: { _ in }, loadOlder: {}),
          enabled: true, reduceMotion: true)
        scroll.layoutIfNeeded()
      }
      show((0..<1500).map { TranscriptTurn(id: "\($0)", text: "Turn \($0)") }, active: "750")
      let distant = try #require(doc.accessibilityElement(at: 1490) as? UIAccessibilityElement)
      show((-100..<1500).map { TranscriptTurn(id: "\($0)", text: "Turn \($0)") }, active: "750")
      let pagedOK =
        doc.index(ofAccessibilityElement: distant) == 1590 && win.views(UIButton.self).count < 50
        && distant.accessibilityActivate() == true && jumps == ["1490"]
      show(
        [
          TranscriptTurn(id: "dup", text: "First"), TranscriptTurn(id: "mid", text: "Middle"),
          TranscriptTurn(id: "dup", text: "Second"),
        ], active: "mid")
      let first = try #require(doc.accessibilityElement(at: 0) as? UIAccessibilityElement)
      let third = try #require(doc.accessibilityElement(at: 2) as? UIAccessibilityElement)
      #expect(
        hitOK && surface.superview == nil && model.surface == nil && pagedOK
          && doc.accessibilityElementCount() == 3 && first !== third
          && doc.index(ofAccessibilityElement: first) == 0
          && doc.index(ofAccessibilityElement: third) == 2)
    }
  }
#endif
