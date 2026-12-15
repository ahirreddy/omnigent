#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension TranscriptTableTextCellGapsTests {
    private func menuEvent(in window: NSWindow) throws -> NSEvent {
      try #require(
        NSEvent.mouseEvent(
          with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
          windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
          pressure: 1))
    }

    private func fileButton(in cell: TranscriptTableTextCell, id: String) throws
      -> TranscriptAttachmentButton
    {
      let cards = try #require(cell.accessoryViews.first as? TranscriptTableFileCards)
      return try #require(
        cards.subviews.compactMap { $0 as? TranscriptAttachmentButton }.first { $0.file?.id == id })
    }

    @Test("A restored answer of only attachments keeps its preview, footer and measured height")
    func attachmentOnlyAnswer() async throws {
      let other = OmnigentUIComponents.Attachment(
        id: "second", kind: .file, title: "archive inventory.csv", reference: "files/inventory")
      let row = Row(
        id: "export", role: .assistant, text: "", attachments: [Self.attachment, other],
        responseId: "export-turn")
      var opened: [String] = []
      var forked: [String] = []
      var actions = ConversationActions()
      actions.openAttachment = { opened.append($0.id) }
      actions.forkFrom = { forked.append($0.id) }
      actions.messageURL = { _ in URL(string: "https://example.com/messages/export") }
      let screen = try await textTableScreen([row], actions: actions)
      defer { screen.close() }
      let cell = try textCell(row.id, in: screen)
      let controller = try tableController(of: screen)
      let index = try #require(controller.model.index(of: row.id))
      let record = controller.model.rows[index]
      let button = try fileButton(in: cell, id: other.id)
      #expect(cell.runs.isEmpty && cell.accessibilityIdentifier() == "message-export")
      let commands = try #require(cell.accessibilityCustomActions())
      #expect(commands.map(\.name) == ["Fork from here", "Copy link"])
      #expect(commands.first?.handler?() == true && forked == [row.id])
      try screen.click(button)
      #expect(opened == [other.id])
      for width in [textCellWidth, 250] {
        cell.show(record, version: controller.model.version(at: index), width: width)
        let hosted = hostedRowHeight(record, controller.environment, width: width)
        let message = try #require(cell.message)
        let far = try #require(
          TranscriptTableTextCell.measuredHeight(
            of: message, style: cell.style, width: width,
            blockHeight: { _, _, _ in 0 }))
        #expect(abs(hosted - cell.idealHeight) <= 1)
        #expect(far == cell.idealHeight)
        #expect(try fileButton(in: cell, id: other.id) === button)
      }
    }

    @Test("File cards keep their focused attachment, current preview action and reference menu")
    func fileCardActions() throws {
      var opened: [String] = []
      let environment = textCellEnvironment {
        $0.conversationActions.openAttachment = { opened.append("old \($0.title)") }
      }
      let style = textCellStyle(environment)
      var first = Self.attachment
      let second = OmnigentUIComponents.Attachment(
        id: "two", kind: .audio, title: "Voice note", reference: "notes/two", mimeType: "audio/mpeg"
      )
      let cell = TranscriptTableTextCell(style: style)
      let window = OffscreenWindow(NSView(), width: 480, height: 240)
      defer { window.close() }
      window.host.addSubview(cell)
      func show(_ files: [OmnigentUIComponents.Attachment], version: Int, width: CGFloat) {
        let row = textCellRow(
          Row(id: "with-files", role: .user, text: "Attached files", attachments: files))
        cell.show(row, version: version, width: width)
        cell.frame = CGRect(x: 0, y: 0, width: width, height: cell.idealHeight)
        window.settle()
      }
      show([first, second], version: 0, width: 480)
      let button = try fileButton(in: cell, id: first.id)
      #expect(button.accessibilityLabel() == "File attachment, notes.txt")
      #expect(button.accessibilityHelp() == "Opens a preview")
      #expect(window.window.makeFirstResponder(button))
      var values = try #require(environment.values)
      values.conversationActions.openAttachment = { opened.append("new \($0.title)") }
      environment.values = values
      first.title = "Updated result"
      first.reference = "files/updated"
      show([second, first], version: 1, width: 190)
      #expect(window.window.firstResponder === button && button.toolTip == first.reference)
      #expect(button.frame.minY > 0)
      try window.press(keyCode: 49, characters: " ")
      #expect(button.accessibilityPerformPress())
      #expect(opened == ["new Updated result", "new Updated result"])
      let event = try menuEvent(in: window.window)
      let menu = try #require(button.menu(for: event))
      #expect(menu.item(at: 0)?.title == "Copy Reference")
      menu.performActionForItem(at: 0)
      #expect(NSPasteboard.general.string(forType: .string) == first.reference)
      first.isEmbedded = true
      show([first], version: 2, width: 190)
      #expect(!button.isEnabled && !button.accessibilityPerformPress())
      #expect(button.menu(for: event) == nil)
      first.kind = .image
      show([first], version: 3, width: 190)
      #expect(try fileButton(in: cell, id: first.id) === button)
      #expect(button.accessibilityLabel() == "Image attachment, Updated result")
    }

    @Test(
      "Mixed image and document history loads only on display and preserves focus on resize",
      arguments: [RowRole.user, .assistant])
    func mixedImageAndFile(role: RowRole) async throws {
      let bytes = try #require(TranscriptFixture.samplePNG)
      var reads: [String] = []
      let previews = AttachmentPreviews { reference in
        reads.append(reference)
        return bytes
      }
      let image = OmnigentUIComponents.Attachment(
        id: "image", kind: .image, title: "View.png", reference: "screenshot")
      let files = [image, Self.attachment]
      let environment = textCellEnvironment { $0.attachmentPreviews = previews }
      let style = textCellStyle(environment)
      let cell = TranscriptTableTextCell(style: style)
      let row = textCellRow(
        Row(id: "mixed", role: role, text: role == .user ? "Look here" : "", attachments: files))
      let estimate = TranscriptTableFileCards.measure(files, width: 190, previews: previews)
      cell.show(row, version: 0, width: 480)
      #expect(reads.isEmpty)
      let cards = try #require(cell.accessoryViews.first as? TranscriptTableFileCards)
      let screen = OffscreenWindow(NSView(), width: 480, height: 300)
      defer { screen.close() }
      screen.host.addSubview(cell)
      let button = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "chat-image-preview"
        })
      #expect(await screen.waitUntil { button.image != nil })
      #expect(reads == ["screenshot"] && button.image?.size == CGSize(width: 96, height: 60))
      #expect(button.accessibilityLabel() == image.title)
      let save = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "chat-image-save" && !$0.isHidden
        })
      let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: output) }
      SystemSideEffects.answer(panel: .OK, panelURL: output)
      #expect(save.accessibilityPerformPress())
      #expect(await screen.waitUntil { FileManager.default.fileExists(atPath: output.path) })
      #expect(try Data(contentsOf: output) == bytes)
      #expect(
        TranscriptTableFileCards.measure(files, width: 190, previews: previews).height
          < estimate.height)
      #expect(screen.window.makeFirstResponder(button))
      cell.show(row, version: 0, width: 190)
      #expect(screen.window.firstResponder === button)
      #expect(try fileButton(in: cell, id: Self.attachment.id).frame.minY > 0)
      try await checkEnlargedImage(button, in: screen)
      #expect(
        cards.subviews.allSatisfy { $0.frame.minX >= 0 && $0.frame.maxX <= cards.frame.width })
    }

    private func checkEnlargedImage(_ button: NSButton, in screen: OffscreenWindow<NSView>)
      async throws
    {
      #expect(button.accessibilityPerformPress())
      let sheet = try #require(screen.window.attachedSheet)
      #expect(sheet is MacChatImagePanel && sheet.title == "View.png")
      let scroll = try #require(screen.allViews.compactMap { $0 as? NSScrollView }.first)
      #expect(
        scroll.allowsMagnification
          && scroll.documentView?.frame.size == CGSize(width: 96, height: 60))
      let zoom = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first { $0.keyEquivalent == "=" })
      let fit = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first { $0.keyEquivalent == "0" })
      #expect(
        zoom.keyEquivalentModifierMask == .command && fit.keyEquivalentModifierMask == .command)
      #expect(zoom.accessibilityPerformPress())
      #expect(scroll.magnification == 1.5)
      #expect(fit.accessibilityPerformPress())
      #expect(scroll.magnification == 1)
      try screen.press(keyCode: 36, characters: "\r")
      #expect(await screen.waitUntil { screen.window.attachedSheet == nil })
      #expect(button.accessibilityPerformPress())
      try screen.press(keyCode: 53, characters: "\u{1b}")
      #expect(await screen.waitUntil { screen.window.attachedSheet == nil })
    }

    @Test("A reused image reference immediately discards the previous session's preview")
    func imageReaderChanges() async throws {
      let bytes = try #require(TranscriptFixture.samplePNG)
      let first = AttachmentPreviews { _ in bytes }
      let second = AttachmentPreviews { _ in Data([0]) }
      var opened: [String] = []
      let environment = textCellEnvironment {
        $0.attachmentPreviews = first
        $0.conversationActions.openAttachment = { opened.append($0.id) }
      }
      let style = textCellStyle(environment)
      var file = Self.attachment
      file.kind = .image
      let row = textCellRow(Row(id: "same", role: .user, attachments: [file]))
      let cell = TranscriptTableTextCell(style: style)
      let screen = OffscreenWindow(NSView(), width: 480, height: 240)
      defer { screen.close() }
      screen.host.addSubview(cell)
      cell.show(row, version: 0, width: 480)
      let preview = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "chat-image-preview"
        })
      #expect(await screen.waitUntil { preview.image != nil })
      var values = try #require(environment.values)
      values.attachmentPreviews = second
      environment.values = values
      #expect(style.refresh())
      cell.show(row, version: 0, width: 480)
      #expect(preview.image == nil && preview.isHidden)
      #expect(
        await screen.waitUntil {
          screen.allViews.contains { $0 is TranscriptAttachmentButton }
        })
      let fallback = try #require(
        screen.allViews.compactMap { $0 as? TranscriptAttachmentButton }.first)
      #expect(fallback.toolTip == WorkspaceImageError.notAnImage.localizedDescription)
      #expect(fallback.accessibilityPerformPress())
      #expect(opened == [file.id])
      #expect(second.geometry.cached("file-1") == nil)
    }

    @Test("The loading indicator starts for a slow preview and stops when its reader is closed")
    func slowImageIndicator() async throws {
      var finishRead: CheckedContinuation<Data, Never>?
      defer { finishRead?.resume(returning: Data()) }
      let previews = AttachmentPreviews { _ in
        await withCheckedContinuation { finishRead = $0 }
      }
      let style = textCellStyle(textCellEnvironment { $0.attachmentPreviews = previews })
      let screen = OffscreenWindow(NSView(), width: 480, height: 240)
      defer { screen.close() }
      let indicator = RecordingProgressIndicator()
      let card = TranscriptAttachmentImage(progress: indicator)
      let photo = OmnigentUIComponents.Attachment(
        id: "photo", kind: .image, title: "Photo", reference: "photo")
      card.show(photo, style: style, fill: .controlBackgroundColor)
      screen.host.addSubview(card)
      #expect(!indicator.animating)
      #expect(await screen.waitUntil { indicator.animating && finishRead != nil })
      previews.invalidate()
      #expect(await screen.waitUntil { !indicator.animating })
    }

    @Test("An old image read finishing after its row is reused cannot replace the new attachment")
    func lateImageRead() async throws {
      let bytes = try #require(TranscriptFixture.samplePNG)
      var pending: CheckedContinuation<Data, Never>?
      defer { pending?.resume(returning: bytes) }
      let previews = AttachmentPreviews { reference in
        if reference == "old" { return await withCheckedContinuation { pending = $0 } }
        return Data([0])
      }
      let style = textCellStyle(textCellEnvironment { $0.attachmentPreviews = previews })
      let cell = TranscriptTableTextCell(style: style)
      let screen = OffscreenWindow(NSView(), width: 480, height: 240)
      defer { screen.close() }
      screen.host.addSubview(cell)
      func show(_ reference: String, version: Int) {
        let file = OmnigentUIComponents.Attachment(
          id: "image", kind: .image, title: "Photo", reference: reference)
        cell.show(
          textCellRow(Row(id: "same", role: .user, attachments: [file])), version: version,
          width: 480)
      }
      show("old", version: 0)
      #expect(await screen.waitUntil { pending != nil })
      show("new", version: 1)
      #expect(
        await screen.waitUntil {
          screen.allViews.compactMap { $0 as? TranscriptAttachmentButton }.first?.file?.reference
            == "new"
        })
      pending?.resume(returning: bytes)
      pending = nil
      await screen.settleTasks(limit: .milliseconds(100))
      #expect(
        !screen.allViews.contains {
          $0.accessibilityIdentifier() == "chat-image-preview" && !$0.isHidden
        })
      #expect(previews.geometry.cached("old") == nil)
    }

    @Test("Inline decoding bounds the bitmap while preserving the full photo dimensions")
    func largeImagePreview() async throws {
      let size = CGSize(width: 2400, height: 1200)
      let image = NSImage(size: size, flipped: false) { rect in
        NSColor.systemBlue.setFill()
        rect.fill()
        return true
      }
      let bytes = try #require(image.tiffRepresentation)
      let thumbnail = try #require(await ChatImageThumbnail.decode(bytes))
      #expect(thumbnail.natural.width >= 2400)
      #expect(thumbnail.pixels.width <= 1120 && thumbnail.pixels.height <= 512)
      #expect(thumbnail.pixels.width == 2 * thumbnail.pixels.height)
      let fitted = ChatImageZoom.fitted(thumbnail.natural, in: CGSize(width: 300, height: 250))
      #expect(fitted == CGSize(width: 300, height: 150))
    }

    @Test("Document cards wrap to the same height as the hosted strip when measured offscreen")
    func fileCardWrap() throws {
      let environment = textCellEnvironment()
      let style = textCellStyle(environment)
      let files = (0..<5).map { index -> OmnigentUIComponents.Attachment in
        var file = Self.attachment
        file.id = "file-\(index)"
        return file
      }
      let host = TranscriptTableAccessoryView.make(environment: environment)
      let native = TranscriptTableFileCards(style: style)
      for width: CGFloat in [90, 180, 220, 320, 670] {
        host.show(.attachments(files), rowID: "files", width: width)
        native.show(.attachments(files), rowID: "files", width: width)
        #expect(host.idealSize.height == native.idealSize.height)
        let frames = native.subviews.map(\.frame)
        #expect(frames.count == files.count)
        #expect(frames.map(\.maxY).max() == host.idealSize.height)
        if width == 90 { #expect(Set(frames.map(\.minY)).count == files.count) }
        if width == 670 { #expect(frames.allSatisfy { $0.minY == 0 }) }
        #expect(native.idealSize == TranscriptTableFileCards.measure(files, width: width))
        #expect(native.subviews.allSatisfy { $0.frame.minX >= 0 && $0.frame.maxX <= width })
      }
    }
  }

  private final class RecordingProgressIndicator: NSProgressIndicator {
    private(set) var animating = false

    override func startAnimation(_ sender: Any?) {
      animating = true
      super.startAnimation(sender)
    }

    override func stopAnimation(_ sender: Any?) {
      animating = false
      super.stopAnimation(sender)
    }
  }
#endif
