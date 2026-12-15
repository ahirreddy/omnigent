#if os(iOS)
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// The iPhone and iPad collection transcript's text rows: settled messages drawn from the
  /// shared document builder and raster, how they size, which rows they take, the prewarm that
  /// draws them ahead, and their place in the list.
  @Suite("Transcript collection text rows", .serialized)
  @MainActor
  struct TranscriptCollectionTextTests {
    @Test("An answer draws as one run down the column, as tall as its drawing and the row's gap")
    func answerSizing() throws {
      let style = textRowStyle()
      #expect(style.isEnabled)
      let answer = TranscriptFixture.answer("a1", "## Step\n\nA paragraph with `code`.\n\n- one")
      let (view, window) = try shownTextRow(answer, style: style)
      defer { window.close() }
      let run = try #require(view.runView)
      let metrics = style.metrics(width: textRowWidth)
      #expect(run.frame.minX == metrics.columnX)
      #expect(run.raster.width == metrics.columnWidth)
      #expect(run.image.showsDrawing)
      #expect(
        view.idealHeight(at: textRowWidth)
          == (run.raster.size.height + Theme.Spacing.row).rounded(.up))
      // Far from view, the same height from the run's size, with no view.
      let message = try #require(style.message(for: textRow(answer), version: 0))
      #expect(
        style.measuredHeight(of: message, width: textRowWidth) == view.idealHeight(at: textRowWidth)
      )
    }

    @Test("A prompt hugs its text in a bubble at the column's trailing edge")
    func promptSizing() throws {
      let style = textRowStyle()
      let (view, window) = try shownTextRow(TranscriptFixture.user("u1", "Short?"), style: style)
      defer { window.close() }
      let metrics = style.metrics(width: textRowWidth)
      let frames = try #require(view.frames)
      let bubble = try #require(frames.bubble)
      #expect(!view.bubbleView.isHidden)
      #expect(abs(bubble.maxX - (metrics.columnX + metrics.columnWidth)) < 0.5)
      #expect(frames.run.width < 100)
      #expect(abs(frames.run.minX - (bubble.minX + Theme.Spacing.large)) < 0.5)
      #expect(
        view.idealHeight(at: textRowWidth) == (bubble.height + Theme.Spacing.row).rounded(.up))
      #expect(view.accessibilityLabel == "You said")
    }

    @Test("An answer's \"Worked for\" line sits under its text, in the row's height")
    func workedLine() throws {
      let style = textRowStyle()
      let (view, window) = try shownTextRow(
        TranscriptFixture.answer("a-worked", "Done."),
        decoration: MessageDecoration(workedFor: 12), style: style)
      defer { window.close() }
      let label = try #require(view.workedLabel)
      let run = try #require(view.runView)
      #expect(!label.isHidden)
      #expect(label.text == TurnElapsed.worked(12))
      #expect(abs(label.frame.minY - (run.raster.size.height + Theme.Spacing.small)) < 0.5)
      #expect(view.idealHeight(at: textRowWidth) >= label.frame.maxY + Theme.Spacing.row)
    }

    @Test("Text rows draw settled answers and prompts; other messages stay the reference")
    func whichRowsDraw() throws {
      let style = textRowStyle()
      func draws(_ message: Row, _ decoration: MessageDecoration = MessageDecoration()) -> Bool {
        style.message(for: textRow(message, decoration: decoration), version: 0) != nil
      }
      #expect(draws(TranscriptFixture.answer("a", "Settled **text**")))
      #expect(draws(TranscriptFixture.user("u", "A prompt")))
      #expect(draws(TranscriptFixture.answer("code", "Run:\n\n```swift\nlet x = 1\n```")))
      var streaming = TranscriptFixture.answer("s", "Still going")
      streaming.isStreaming = true
      #expect(draws(streaming))
      var complex = TranscriptFixture.answer(
        "s-code", streaming.text + "\n\n```swift\nprint(1)\n```")
      complex.isStreaming = true
      #expect(!draws(complex))
      #expect(
        draws(TranscriptFixture.answer("last", "Done"), MessageDecoration(showsActions: true)))
      // A trailing figure leaves the answer's prose selectable in its native row.
      #expect(draws(TranscriptFixture.answer("math", "Cost:\n\n$$\nT(n) = n\n$$")))
      #expect(!draws(TranscriptFixture.answer("graph", "```mermaid\ngraph TD\n  A --> B\n```")))
      #expect(!draws(TranscriptFixture.answer("middle", "First\n\n$$\nx\n$$\n\nLast")))
      var interrupted = TranscriptFixture.answer("i", "Partial")
      interrupted.interrupted = true
      #expect(draws(interrupted))
      interrupted.id = "interrupted-with-file"
      interrupted.attachments = [
        Attachment(id: "output", kind: .file, title: "Notes", reference: "notes")
      ]
      #expect(draws(interrupted))
      interrupted.id = "interrupted-with-image"
      interrupted.attachments[0].kind = .image
      #expect(draws(interrupted))
      #expect(draws(TranscriptFixture.user("long", String(repeating: "word ", count: 3_000))))
      // Plain output uses the general row layout.
      let off = textRowStyle { $0.transcriptAppearance.outputRendering = .plain }
      #expect(off.message(for: textRow(TranscriptFixture.answer("a", "Text")), version: 0) == nil)
    }

    @Test("A larger text size draws the text larger, and the row taller")
    func dynamicType() throws {
      let answer = TranscriptFixture.answer("a-type", "A paragraph that wraps onto more lines.")
      let regular = textRowStyle()
      let large = textRowStyle { $0.dynamicTypeSize = .init(.accessibilityLarge) }
      #expect(large.ramp.body > regular.ramp.body + 6)
      let message = try #require(regular.message(for: textRow(answer), version: 0))
      let small = try #require(regular.measuredHeight(of: message, width: textRowWidth))
      let largeMessage = try #require(large.message(for: textRow(answer), version: 0))
      let big = try #require(large.measuredHeight(of: largeMessage, width: textRowWidth))
      #expect(big > small + 20)
    }

    @Test("Messages asked for ahead build and draw off the main actor; offered ones only lay out")
    func prewarm() async throws {
      // Only the most recent drawing fits.
      let rasters = MessageTextRasters(byteLimit: 1)
      let sizes = MessageTextSizes(limit: 64)
      let documents = MessageTextDocuments(limit: 8)
      let prewarm = MessageTextRunPrewarm(
        limit: 8, workers: 2, documents: documents, rasters: rasters, sizes: sizes)
      let style = textRowStyle()
      let palette = try #require(style.palette)
      let rasterStyle = try #require(style.rasterStyle)
      prewarm.note(
        MessageTextRunPrewarm.Context(palette: palette, width: 300, scale: 2, raster: rasterStyle))
      let wanted = "Drawn **ahead** of the scroll."
      let offered = "Only laid out."
      func key(_ text: String) -> MessageTextDocumentKey {
        MessageTextDocumentKey(text: text, piece: 0, style: palette.style, linked: [], math: [])
      }
      let fromRow = documents.document(for: key(wanted)) {
        var builder = MessageTextBuilder(palette: palette)
        return builder.document(MarkdownCache.shared.blocks(for: wanted))
      }
      let drawnKey = MessageTextRasterKey(document: fromRow.serial, width: 300, scale: 2)
      prewarm.prioritize([wanted], at: [0])
      prewarm.offer(offered)
      for _ in 0..<200 {
        if let laid = documents.cached(key(offered)), rasters.contains(drawnKey),
          sizes.size(document: laid.serial, width: 300) != nil
        {
          break
        }
        try await Task.sleep(for: .milliseconds(20))
      }
      let laid = try #require(documents.cached(key(offered)))
      let offeredKey = MessageTextRasterKey(document: laid.serial, width: 300, scale: 2)
      #expect(rasters.contains(drawnKey))
      #expect(sizes.size(document: fromRow.serial, width: 300) != nil)
      #expect(!rasters.contains(offeredKey))
      #expect(sizes.size(document: laid.serial, width: 300) != nil)
      for (text, drawing) in [(offered, offeredKey), (wanted, drawnKey)] {
        try #require(!rasters.contains(drawing))
        prewarm.prioritize([text], at: [1])
        for _ in 0..<200 where !rasters.contains(drawing) {
          try await Task.sleep(for: .milliseconds(10))
        }
        try #require(rasters.contains(drawing))
      }
    }

    // MARK: In the collection

    func screen(_ conversation: LiveConversation) async throws
      -> (InProcessWindow, TranscriptCollectionController)
    {
      let window = try InProcessWindow(
        controller: CollectionHost(
          conversation: conversation, surroundings: CollectionSurroundings(), actions: .init()),
        width: textRowWidth, height: 852)
      await window.settle(.milliseconds(300))
      let list = try #require(
        window.views(UICollectionView.self).first { $0.delegate is TranscriptCollectionController })
      let controller = try #require(list.delegate as? TranscriptCollectionController)
      return (window, controller)
    }

    @Test("In the list, settled messages show in text rows at their measured heights")
    func inTheList() async throws {
      let conversation = collectionSession()
      let (window, controller) = try await screen(conversation)
      defer { window.close() }
      var text = 0
      for case let cell as TranscriptCollectionCell in controller.collectionView.visibleCells {
        guard let host = cell.host, let id = host.shownID,
          let measured = controller.model.heights.measurement(of: id)
        else { continue }
        #expect(abs(cell.bounds.height - measured.height) < 1, "\(id)")
        if id == "a-last" {
          #expect((host as? TranscriptCollectionTextView)?.prose != nil)
        } else if id.hasPrefix("a") || id.hasPrefix("u") {
          #expect(host is TranscriptCollectionTextView, "\(id)")
          text += 1
        }
      }
      #expect(text >= 2)
      #expect(controller.textViewsMade >= text)
    }

    @Test("The latest answer releases its live text surface when the next turn starts")
    func settlesIntoText() async throws {
      let conversation = collectionSession()
      let (window, controller) = try await screen(conversation)
      defer { window.close() }
      func host(_ id: String) -> (any TranscriptCollectionRowView)? {
        controller.model.index(of: id).flatMap(controller.realizedHost(at:))
      }
      #expect((host("a-last") as? TranscriptCollectionTextView)?.prose != nil)
      conversation.append(
        TranscriptFixture.user("u-next", "Next?"),
        TranscriptFixture.answer("a-next", "Sure.", responseID: "r-next"))
      await window.settle(.milliseconds(300))
      #expect(host("a-last") is TranscriptCollectionTextView)
      #expect((host("a-next") as? TranscriptCollectionTextView)?.prose != nil)
      let index = try #require(controller.model.index(of: "a-last"))
      let cell = try #require(
        controller.collectionView.cellForItem(at: IndexPath(item: index, section: 0)))
      let measured = try #require(controller.model.heights.measurement(of: "a-last"))
      #expect(abs(cell.bounds.height - measured.height) < 1)
    }

    @Test("Turning the window draws the rows on screen at the new width off the main thread")
    func rotationDrawsAhead() async throws {
      let conversation = collectionSession(turns: 16)
      // Text of its own: the drawings other suites turn to the same width are kept process-wide.
      let marker = UUID().uuidString
      for index in conversation.state.rows.indices {
        conversation.state.rows[index].text += " \(marker)"
      }
      let (window, controller) = try await screen(conversation)
      defer { window.close() }
      let list = controller.collectionView
      controller.scrollViewWillBeginDragging(list)
      list.contentOffset.y -= 1400
      list.layoutIfNeeded()
      controller.scrollViewDidEndDragging(list, willDecelerate: false)
      // Idle measuring and the prewarm reach the rows around the reader.
      await window.settle(.milliseconds(900))
      let anchor = try #require(controller.readingAnchor())
      let drawn = controller.textStyle.drawnNow
      func textViews() -> [TranscriptCollectionTextView] {
        list.visibleCells.compactMap {
          ($0 as? TranscriptCollectionCell)?.host as? TranscriptCollectionTextView
        }
      }
      window.window.frame = CGRect(x: 0, y: 0, width: 852, height: 393)
      window.window.layoutIfNeeded()
      list.layoutIfNeeded()
      // The pass that took the width drew nothing: the rows show their old drawings, fitted.
      #expect(controller.textStyle.drawnNow == drawn)
      let turned = textViews()
      #expect(!turned.isEmpty)
      #expect(turned.allSatisfy { $0.runView?.image.showsDrawing == true })
      #expect(turned.contains { $0.awaitedWidth != nil })
      for _ in 0..<50 where textViews().contains(where: { $0.awaitedWidth != nil }) {
        await window.settle(.milliseconds(40))
      }
      for view in textViews() {
        let message = try #require(view.message)
        let run = try #require(view.runView)
        #expect(view.awaitedWidth == nil)
        let width = controller.textStyle.textWidth(of: message, width: controller.model.width)
        #expect(run.raster.width == width)
        #expect(run.transform == .identity)
        #expect(run.image.showsDrawing)
      }
      #expect(controller.readingAnchor()?.id == anchor.id)
    }
  }
  extension TranscriptCollectionTextTests {
    @Test("Folded and open chat use the full pane for answers and long prompts")
    func hingedPaneMetrics() {
      let panes: [(CGFloat, LayoutWidth)] = [(390, .compact), (690, .regular), (900, .regular)]
      for (width, layout) in panes {
        let leading: CGFloat = layout == .compact ? 8 : 16
        for direction in [InterfaceDirection.leftToRight, .rightToLeft] {
          let style = textRowStyle {
            $0.layoutWidth = layout
            $0.hingePosture = layout == .compact ? .closed : .fullyOpen
            $0.layoutDirection = direction
            $0.transcriptAppearance = TranscriptAppearance(contentWidth: .edgeToEdge)
          }
          let metrics = style.metrics(width: width)
          #expect(metrics.columnWidth == width - leading - 8)
          #expect(metrics.columnX == (direction == .leftToRight ? leading : 8))
          let textWidth = metrics.promptWidth(layout)
          #expect(textWidth == metrics.columnWidth - 24)
          let prompt = TranscriptCollectionTextFrames(
            role: .user, runSize: CGSize(width: textWidth, height: 90),
            metrics: metrics, mirrored: direction == .rightToLeft, workedHeight: nil)
          #expect(prompt.bubble?.minX == metrics.columnX)
          #expect(prompt.bubble?.width == metrics.columnWidth)
        }
        let cli = TranscriptTableCLIColumn(
          rowWidth: width, points: 16, layoutWidth: layout, maxWidth: .infinity,
          scale: 2, hasHinge: true)
        #expect(cli.leading >= 16 * CLIFontSize.characterRatio * CGFloat(CLIMetrics.markerColumns))
        #expect(abs(width - cli.leading - cli.width - 8) < 1)
      }
      let reading = textRowStyle {
        $0.layoutWidth = .regular
        $0.hingePosture = .fullyOpen
        $0.transcriptAppearance = TranscriptAppearance(contentWidth: .reading)
      }
      #expect(reading.metrics(width: 900).columnWidth == Theme.transcriptWidth)
    }

    @Test("Unwrapped code scrolls on a narrow phone and keeps the choice when its row returns")
    func codeWrap() async throws {
      let defaults = UserDefaults.standard
      let previous = defaults.object(forKey: codeBlockWordWrapKey)
      defer { defaults.set(previous, forKey: codeBlockWordWrapKey) }
      defaults.set(true, forKey: codeBlockWordWrapKey)
      let conversation = collectionSession(turns: 16)
      let line = String(repeating: "0123456789", count: 32)
      let codeIndex = try #require(conversation.state.rows.firstIndex { $0.id == "a-last" })
      conversation.state.rows[codeIndex].text = "A long line:\n\n```swift\n\(line)\n```"
      conversation.append(
        TranscriptFixture.user("u-next", "Next?"),
        TranscriptFixture.answer("a-next", "Done.", responseID: "r-next"))
      let (window, controller) = try await screen(conversation)
      defer { window.close() }
      let index = try #require(controller.model.index(of: "a-last"))
      let drawn = try #require(controller.realizedHost(at: index) as? TranscriptCollectionTextView)
      let header = try #require(drawn.runView?.chromeViews.values.first as? MessageTextCodeControls)
      let wrappedHeight = drawn.idealHeight(at: textRowWidth)
      header.wrapButton.sendActions(for: .primaryActionTriggered)
      await window.settle(.milliseconds(300))
      #expect(!defaults.bool(forKey: codeBlockWordWrapKey))
      let hosted = try #require(controller.realizedHost(at: index) as? TranscriptCollectionRowHost)
      #expect(hosted.idealHeight(at: textRowWidth) < wrappedHeight)
      let prose = try #require(
        window.views(MessageTextSelectionView.self).first { $0.isDescendant(of: hosted.rowView) })
      #expect(prose.text == "A long line:")
      let panel = try #require(
        window.views(MobileBoundedCodeBlock.Panel.self).first {
          $0.isDescendant(of: hosted.rowView)
        })
      #expect(panel.text.text == line)
      let scroller = panel.sideways
      #expect(scroller.contentSize.width > scroller.bounds.width + 100)
      scroller.setContentOffset(CGPoint(x: 100, y: 0), animated: false)
      #expect(scroller.contentOffset.x == 100)
      controller.show("u10", at: .top)
      await window.settle()
      #expect(controller.realizedHost(at: index) == nil)
      controller.show("a-last", at: .center)
      await window.settle(.milliseconds(300))
      let restored = try #require(
        controller.realizedHost(at: index) as? TranscriptCollectionRowHost)
      let wrap = try #require(
        window.views(TouchCodeWrapButton.self).first { $0.isDescendant(of: restored.rowView) })
      #expect(!wrap.isSelected)
      wrap.sendActions(for: .primaryActionTriggered)
      await window.settle(.milliseconds(300))
      #expect(defaults.bool(forKey: codeBlockWordWrapKey))
      let wrapped = try #require(
        controller.realizedHost(at: index) as? TranscriptCollectionTextView)
      #expect(abs(wrapped.idealHeight(at: textRowWidth) - wrappedHeight) < 1)
    }
  }

  extension TranscriptCollectionTextTests {
    @Test("Changing Bold Text replaces the cached document for a conversation row")
    func boldText() throws {
      let style = textRowStyle { $0.legibilityWeight = .regular }
      let row = textRow(TranscriptFixture.answer("a-weight", "A paragraph with **emphasis**."))
      func document() throws -> MessageTextDocument {
        let message = try #require(style.message(for: row, version: 0))
        return try #require(style.document(for: message))
      }
      let before = try document()
      let serial = style.serial
      style.environment.values?.legibilityWeight = .bold
      #expect(style.refresh())
      #expect(style.serial > serial)
      let after = try document()
      #expect(after.serial != before.serial)
      let font = try #require(
        unsafe after.text.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
      let original = try #require(
        unsafe before.text.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
      #expect(font == UIFont.systemFont(ofSize: original.pointSize, weight: .semibold))
      #expect(!style.refresh())
      #expect(try document() === after)
    }
  }
#endif
