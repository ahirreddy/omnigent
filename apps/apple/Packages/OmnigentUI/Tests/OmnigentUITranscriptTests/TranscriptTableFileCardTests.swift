#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents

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
      let window = OffscreenWindow(Color.clear, width: 480, height: 240)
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
      #expect(cell.accessoryViews.first is TranscriptTableAccessoryView)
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
        #expect(native.idealSize == TranscriptTableFileCards.measure(files, width: width))
        #expect(native.subviews.allSatisfy { $0.frame.minX >= 0 && $0.frame.maxX <= width })
      }
    }
  }
#endif
