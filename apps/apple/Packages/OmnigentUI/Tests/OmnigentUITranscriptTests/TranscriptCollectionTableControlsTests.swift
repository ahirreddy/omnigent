#if os(iOS)
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension TranscriptCollectionTextInputTests {
    @Test(
      "A table after code scrolls on a phone and rejoins the drawing at full width",
      arguments: [false, true])
    func tableAfterCode(followedByTasks: Bool) async throws {
      let answer = codeAndWideTable(followedByTasks: followedByTasks)
      var opened: [String] = []
      let style = textRowStyle { $0.openURL = { opened.append($0.absoluteString) } }
      style.notePrewarms(width: textRowWidth)
      let row = textRow(answer)
      let message = try #require(style.message(for: row, version: 0))
      #expect(message.canPrewarmDrawing && !message.usesDrawingHeight)
      if followedByTasks {
        let sized = try #require(style.document(for: message))
        _ = style.size(of: sized, width: style.metrics(width: textRowWidth).columnWidth)
        #expect(!style.readyToMeasure(message, width: textRowWidth))
      }
      MessageTextRunPrewarm.answers.prioritize([answer.text], at: [0])
      for _ in 0..<200 where !style.readyToMeasure(message, width: textRowWidth) {
        try await Task.sleep(for: .milliseconds(10))
      }
      #expect(style.readyToMeasure(message, width: textRowWidth))
      let (view, window) = try shownTextRow(answer, style: style)
      defer { window.close() }
      #expect(style.drawnNow == 0)
      let body = try #require(view.document)
      #expect(body.text.string.contains("total") && !body.text.string.contains("Alpha"))
      for width: CGFloat in [textRowWidth, 980, textRowWidth] {
        style.notePrewarms(width: width)
        view.show(row, version: 0, width: width)
        view.frame.size = CGSize(width: width, height: view.idealHeight(at: width))
        view.layoutIfNeeded()
        #expect(window.views(MessageTextTableControls.self).count == 1)
        if width == textRowWidth {
          #expect(view.document === body)
          try checkNarrowTable(view, in: window, followedByTasks: followedByTasks)
          #expect(opened == (followedByTasks ? ["https://example.com/check"] : []))
          opened.removeAll()
        } else {
          #expect(view.figures == nil)
          #expect(view.document?.text.string.contains("Alpha") == true)
          #expect(view.document?.text.string.contains("Follow up") == followedByTasks)
        }
      }
    }

    private func checkNarrowTable(
      _ view: TranscriptCollectionTextView, in window: InProcessWindow, followedByTasks: Bool
    ) throws {
      let figures = try #require(view.figures)
      let run = try #require(view.runView)
      #expect(figures.frame.minY >= run.frame.maxY && figures.frame.height > 0)
      #expect(figures.frame.maxY <= view.bounds.height)
      let grid = try #require(window.views(MobileRichTable.self).first)
      #expect(grid.contentSize.width > grid.bounds.width)
      #expect(!window.views(UITextView.self).contains { $0.text.contains("Follow up") })
      let tail = window.views(MessageTextRunView.self).filter { $0.isDescendant(of: figures) }
      #expect(tail.count == (followedByTasks ? 1 : 0))
      guard let drawing = tail.first else { return }
      let link = try #require(drawing.raster.links.first)
      let point = CGPoint(x: link.rect.midX, y: link.rect.midY + drawing.raster.topInset)
      drawing.tap(at: point)
      drawing.beginSelecting(at: point)
      let task = try #require(drawing.live)
      #expect(task.isSelectable && task.text.contains("Follow up"))
      #expect(
        task.convert(task.bounds, to: figures).minY >= grid.convert(grid.bounds, to: figures).maxY)
      view.didLeaveScreen()
      #expect(drawing.isReleased && drawing.live == nil)
      view.show(textRow(codeAndWideTable(followedByTasks: true)), version: 0, width: textRowWidth)
      #expect(!drawing.isReleased)
    }

    @Test(
      "Sideways blocks prewarm their size without evicting visible drawings",
      arguments: [
        ("| Name | Description |\n| --- | --- |\n| Item | A long description |", true),
        ("```swift\nlet count = 100\n```", false),
      ])
    func prewarmSidewaysBlock(markdown: String, wrapsCode: Bool) async throws {
      let style = textRowStyle()
      let palette = try #require(style.palette)
      let raster = try #require(style.rasterStyle)
      let documents = MessageTextDocuments(limit: 2)
      let rasters = MessageTextRasters(byteLimit: 1)
      let sizes = MessageTextSizes(limit: 2)
      let prewarm = MessageTextRunPrewarm(
        limit: 2, workers: 1, documents: documents, rasters: rasters, sizes: sizes)
      prewarm.note(
        .init(palette: palette, width: 120, scale: 2, raster: raster, wrapsCode: wrapsCode))
      let key = MessageTextDocumentKey(
        text: markdown, piece: 0, style: palette.style, linked: [], math: [])
      prewarm.prioritize([markdown], at: [0])
      for _ in 0..<200 {
        if let document = documents.cached(key),
          sizes.size(document: document.serial, width: 120) != nil
        {
          break
        }
        try await Task.sleep(for: .milliseconds(10))
      }
      let document = try #require(documents.cached(key))
      #expect(document.run.needsHorizontalScroll(width: 120, wrapsCode: wrapsCode))
      #expect(!document.run.needsHorizontalScroll(width: 800, wrapsCode: true))
      #expect(sizes.size(document: document.serial, width: 120) != nil)
      #expect(!rasters.contains(.init(document: document.serial, width: 120, scale: 2)))
    }

    @Test(
      "An oversized table measured just ahead of the viewport keeps its scrollable view",
      arguments: [false, true])
    func measuredWideTable(afterText: Bool) async throws {
      let conversation = collectionSession(turns: 20)
      let source = """
        | Description | Details |
        | --- | --- |
        | A wide description that wraps | More details that wrap here |
        """
      let markdown = (afterText ? "Here are the details.\n\n" : "") + source
      conversation.state.rows.insert(TranscriptFixture.answer("wide", markdown), at: 0)
      let screen = try await collectionScreen(conversation)
      defer { screen.window.close() }
      let controller = screen.controller
      let index = try #require(controller.model.index(of: "wide"))
      try #require(controller.cellKind(at: index) == .text(.answer))
      _ = controller.measureKeeping(index)
      let area = controller.frame(ofRow: index)
      #expect(controller.prepareParkedTables(in: area, until: 0) == !afterText)
      #expect(controller.prepareParkedTables(in: area, until: .infinity))
      #expect(controller.prepareParkedTables(in: area, until: 0))
      let kind = controller.cellKind(at: index)
      try #require(kind == (afterText ? .text(.answer) : .hosted(.answer)))
      let parked = controller.pool.take(id: "wide", kind: kind)
      let measured = try #require(parked)
      #expect(measured.shownID == "wide")
      if afterText {
        let figures = try #require((measured as? TranscriptCollectionTextView)?.figures)
        #expect(figures.height > 0)
        #expect(figures.subviews.first?.frame == figures.bounds)
      }
      controller.pool.park(measured)
      let cell = TranscriptCollectionCell(frame: .zero)
      controller.configure(cell, at: index)
      #expect(cell.host === measured)
    }

    private func inlineTable(_ transform: (inout NativeViewContext) -> Void = { _ in }) throws
      -> (MessageTextTableControls, InProcessWindow)
    {
      let (row, window) = try shownTextRow(
        TranscriptFixture.answer("grid", "| A | B |\n| --- | --- |\n| 1 | 2 |"),
        style: textRowStyle(transform))
      let run = try #require(row.runView)
      let controls = try #require(run.chromeViews.values.first as? MessageTextTableControls)
      #expect(run.accessibilityElements?.contains { ($0 as? UIView) === controls } == true)
      #expect(!run.acceptsTextGesture(on: controls.buttons[.expand]))
      #expect(run.acceptsTextGesture(on: run))
      return (controls, window)
    }

    private final class PresentationHost: UIViewController {
      var exported: UIDocumentPickerViewController?

      override func present(
        _ controller: UIViewController, animated: Bool, completion: (() -> Void)? = nil
      ) {
        if let picker = controller as? UIDocumentPickerViewController { exported = picker }
        super.present(controller, animated: animated, completion: completion)
      }
    }

    private func presentedTable() async throws
      -> (MessageTextTableControls, InProcessWindow)
    {
      let conversation = collectionSession(turns: 0)
      conversation.state.rows.insert(
        TranscriptFixture.answer("grid", "| A | B |\n| --- | --- |\n| 1 | 2 |", responseID: "grid"),
        at: 0)
      let host = PresentationHost()
      host.view = TranscriptView(state: conversation.state)
        .makeView(in: NativeViewContext().setting(\.layoutWidth, .compact))
      let window = try InProcessWindow(controller: host)
      await window.settle()
      let controls = try #require(window.views(MessageTextTableControls.self).first)
      return (controls, window)
    }

    @Test("Wide cells keep their space and each column keeps its alignment")
    func tableAlignedStops() {
      let columns = MessageTableColumns(
        widths: [200, 50, 50], alignments: [.leading, .center, .trailing],
        indent: MessageTableColumns.cellInset)
      let constrained = columns.tabs(filling: 380)
      #expect(constrained == columns.tabs)
      let filled = columns.tabs(filling: 440)
      #expect(filled.map(\.alignment) == [.center, .right])
      #expect(filled.map(\.location) == [288, 416])
    }

    @Test("Table links, selection and accessibility share the grid columns at each layout width")
    func tableColumnsAfterResize() throws {
      var visited: [URL] = []
      let style = textRowStyle { values in
        values.openURL = { url in
          visited.append(url)
        }
      }
      let source =
        "| Source | Target |\n| --- | --- |\n| [Alpha](https://example.com/a) | [Delta](https://example.com/b) |"
      let (row, window) = try shownTextRow(TranscriptFixture.answer("grid", source), style: style)
      defer { window.close() }
      let run = try #require(row.runView)
      let document = try #require(row.document)
      let palette = try #require(style.rasterStyle)
      let original = NSAttributedString(attributedString: document.text)
      for width: CGFloat in [312, 672] {
        let raster = MessageTextRaster.make(document.run, width: width, scale: 2, style: palette)
        row.adopt(document, raster: raster)
        run.frame.size = CGSize(width: width, height: raster.size.height)
        run.layoutIfNeeded()
        let first = try #require(raster.links.first)
        let second = try #require(raster.links.last)
        let columnWidth = (width - 2 * MessageTextMetrics.small) / 2
        #expect(abs(second.rect.minX - first.rect.minX - columnWidth) < 1)
        let point = CGPoint(x: second.rect.midX, y: second.rect.midY + raster.topInset)
        if run.live == nil {
          run.tap(at: point)
          #expect(visited == [second.url])
          run.beginSelecting(at: point)
        }
        let live = try #require(run.live)
        let selection = try #require(live.selectedTextRange)
        #expect(live.copiedText == "Delta")
        #expect(abs(live.firstRect(for: selection).minX - second.rect.minX) < 1)
        let range = try #require(document.links.last?.range)
        let frame = MessageTextRunFrames(document.run, width: width).frame(of: range)
        #expect(frame.contains(point))
      }
      #expect(document.text.isEqual(to: original))
    }

    @Test("An expanded table keeps its two export controls and updates the copied content")
    func expandedExportControls() throws {
      let (controls, window) = try inlineTable()
      defer { window.close() }
      let copy = try #require(controls.buttons[.copy])
      let expand = try #require(controls.buttons[.expand])
      var expanded = false
      controls.onExpand = { expanded = true }
      expand.sendActions(for: .primaryActionTriggered)
      #expect(expanded)
      controls.showsExpand = false
      let exposed = try #require(controls.accessibilityElements as? [UIButton])
      #expect(
        exposed.map(\.accessibilityIdentifier) == [
          "markdown.table.copy", "markdown.table.download",
        ])
      #expect(expand.isHidden)
      controls.table = MarkdownTable(
        header: [AttributedString("Updated")], rows: [], alignments: [.leading])
      let actions = try #require(copy.menu?.children as? [UIAction])
      let tsv = try #require(actions.first { $0.title == "Copy as TSV" })
      copy.sendAction(tsv)
      #expect(UIPasteboard.general.string == "Updated\n")
      controls.showsExpand = true
      #expect(!expand.isHidden)
      #expect(controls.buttons[.copy] === copy)
    }

    @Test(
      "Narrow inline tables keep three full touch targets in reading order",
      arguments: [false, true])
    func tableTargets(rtl: Bool) throws {
      let (controls, window) = try inlineTable {
        $0.layoutDirection = rtl ? .rightToLeft : .leftToRight
      }
      defer { window.close() }
      let buttons = try #require(controls.accessibilityElements as? [UIButton])
      #expect(
        buttons.map(\.accessibilityLabel) == ["Copy table", "Download table", "Expand table"])
      #expect(
        buttons.map(\.accessibilityIdentifier) == MarkdownTableControl.allCases.map(\.identifier))
      #expect(controls.bounds.width >= 140)
      for button in buttons {
        #expect(button.bounds.size == CGSize(width: 44, height: 44))
        #expect(controls.bounds.contains(button.frame))
        #expect(
          controls.hitTest(CGPoint(x: button.frame.midX, y: button.frame.midY), with: nil)
            === button)
      }
      #expect((buttons[0].frame.minX > buttons[2].frame.minX) == rtl)
      #expect(buttons[0].showsMenuAsPrimaryAction && buttons[1].showsMenuAsPrimaryAction)
      #expect(
        buttons[0].menu?.children.map(\.title) == [
          "Copy as Markdown", "Copy as CSV", "Copy as TSV",
        ])
      #expect(buttons[1].menu?.children.map(\.title) == ["Download CSV", "Download Markdown"])
    }

    @Test("A toolbar narrower than its targets scrolls and returns to normal after resizing")
    func narrowTableTargets() throws {
      let (controls, window) = try inlineTable()
      defer { window.close() }
      let expand = try #require(controls.buttons[.expand])
      controls.frame.size.width = 96
      controls.layoutIfNeeded()
      let scroll = try #require(expand.superview as? UIScrollView)
      #expect(scroll.contentSize.width >= 140)
      scroll.contentOffset.x = scroll.contentSize.width - scroll.bounds.width
      let point = expand.convert(CGPoint(x: 22, y: 22), to: controls)
      #expect(controls.bounds.contains(point))
      #expect(controls.hitTest(point, with: nil) === expand)
      controls.frame.size.width = 300
      controls.layoutIfNeeded()
      #expect(expand.superview === controls)
    }

    @Test("Every native Copy menu item copies its format; the symbols follow Dynamic Type")
    func tableCopyFormats() throws {
      let (normal, window) = try inlineTable()
      defer { window.close() }
      let copy = try #require(normal.buttons[.copy])
      let actions = try #require(copy.menu?.children as? [UIAction])
      let content = ["| A | B |\n| --- | --- |\n| 1 | 2 |\n", "A,B\n1,2\n", "A\tB\n1\t2\n"]
      #expect(actions.count == content.count)
      for (action, expected) in zip(actions, content) {
        copy.sendAction(action)
        #expect(UIPasteboard.general.string == expected)
      }
      let (larger, second) = try inlineTable { $0.dynamicTypeSize = .init(.accessibilityMedium) }
      defer { second.close() }
      let smallIcon = try #require(copy.currentImage)
      let largeIcon = try #require(larger.buttons[.copy]?.currentImage)
      #expect(largeIcon.size.height > smallIcon.size.height)
    }

    @Test(
      "Both Download items offer the expected file in Files and release it afterwards",
      arguments: [false, true])
    func tableDownload(markdown: Bool) async throws {
      let (controls, window) = try await presentedTable()
      defer { window.close() }
      let button = try #require(controls.buttons[.download])
      let items = try #require(button.menu?.children as? [UIAction])
      button.sendAction(try #require(markdown ? items.last : items.first))
      await window.settle()
      let host = try #require(window.controller as? PresentationHost)
      let picker = try #require(host.exported)
      let url = try #require((picker.delegate as? MessageTextExportFile)?.url)
      #expect(url.lastPathComponent == (markdown ? "table.md" : "table.csv"))
      let bytes = try String(contentsOf: url, encoding: .utf8)
      #expect(bytes == (markdown ? "| A | B |\n| --- | --- |\n| 1 | 2 |\n" : "A,B\n1,2\n"))
      if markdown {
        picker.delegate?.documentPickerWasCancelled?(picker)
      } else {
        picker.delegate?.documentPicker?(picker, didPickDocumentsAt: [])
      }
      #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test("Expand opens the existing full-screen table and Done returns to the same toolbar")
    func expandNativeTable() async throws {
      let (controls, window) = try await presentedTable()
      defer { window.close() }
      let expand = try #require(controls.buttons[.expand])
      #expect(window.controller.presentedViewController == nil)
      #expect(window.shows("markdown.table.expand"))
      expand.sendActions(for: .primaryActionTriggered)
      await window.settle(.milliseconds(400))
      let presented = try #require(window.controller.presentedViewController)
      #expect(presented.modalPresentationStyle == .fullScreen)
      let opening = ContinuousClock.now + .seconds(3)
      while presented.isBeingPresented || presented.transitionCoordinator != nil
        || !window.shows("markdown.table.done")
      {
        if ContinuousClock.now >= opening { break }
        await window.settle()
      }
      #expect(!presented.isBeingPresented)
      try await window.activate("markdown.table.done")
      let closing = ContinuousClock.now + .seconds(3)
      while window.controller.presentedViewController != nil, ContinuousClock.now < closing {
        await window.settle()
      }
      #expect(window.controller.presentedViewController == nil)
      #expect(controls.buttons[.expand] === expand)
    }
  }
#endif
