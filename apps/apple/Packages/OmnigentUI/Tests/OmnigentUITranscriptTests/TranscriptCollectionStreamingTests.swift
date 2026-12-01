#if os(iOS)
  import OmnigentViewTesting
  import SwiftUI
  import Testing
  import UIKit

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension TranscriptCollectionTextTests {
    @Test(
      "Streaming prose retains the selection, links, and TextKit view across edits and settlement",
      arguments: [393.0, 1024.0])
    func streamingEdits(width: Double) throws {
      let style = textRowStyle { $0.layoutWidth = width > 600 ? .regular : .compact }
      let cell = TranscriptCollectionTextView(style: style)
      let stem = "# Heading\n\nFind [this](https://example.org).\n\n"
      var row = TranscriptFixture.answer("live", stem + "Start")
      row.isStreaming = true
      cell.show(textRow(row), version: 0, width: width)
      let editor = try #require(cell.prose?.textView)
      let selection = NSRange(location: 0, length: 4)
      editor.selectedRange = selection
      let initial = try #require(cell.document)
      let marker = try #require(
        unsafe initial.text.attribute(.messageAccessibility, at: 0, effectiveRange: nil)
          as? MessageAccessibilityMark)
      #expect(editor.accessibilityIdentifier == "message-text-live")
      #expect(
        unsafe editor.attributedText.attribute(
          .accessibilityTextHeadingLevel, at: 0, effectiveRange: nil) as? Int == 1)
      #expect(initial.links.first?.url.absoluteString == "https://example.org")
      row.text += " grows."
      cell.show(textRow(row), version: 1, width: width)
      let grown = try #require(cell.document)
      #expect(
        unsafe grown.text.attribute(.messageAccessibility, at: 0, effectiveRange: nil)
          as? MessageAccessibilityMark === marker)
      #expect(editor.selectedRange == selection)
      #expect(initial.text.string.hasSuffix("Start"))
      #expect(editor.text.hasSuffix("Start grows."))
      #expect(editor.copiedText == "Head")
      let before = editor.frame.height
      var values = try #require(style.environment.values)
      values.dynamicTypeSize = .accessibility2
      style.environment.values = values
      style.refresh()
      cell.show(textRow(row), version: 1, width: width)
      #expect(editor.frame.height > before)
      #expect(editor.selectedRange == selection)
      row.text = "**No**"
      cell.show(textRow(row), version: 2, width: width)
      #expect(editor.text == "No")
      #expect(editor.copiedText == "No")
      #expect(editor.selectedRange == NSRange(location: 0, length: 2))
      row.isStreaming = false
      cell.show(
        textRow(row, decoration: MessageDecoration(showsActions: true)), version: 3, width: width)
      #expect(cell.prose?.textView === editor)
      #expect(editor.selectedRange == NSRange(location: 0, length: 2))
      #expect(cell.document?.endsOpen == false)
      #expect(style.drawnNow == 0)
    }

    @Test(
      "A streaming status reuses its native glyph, adapts to reading settings and gives way to actions"
    )
    func nativeResponding() throws {
      let style = textRowStyle()
      let cell = TranscriptCollectionTextView(style: style)
      var row = TranscriptFixture.answer("answer", "First")
      row.isStreaming = true
      cell.show(textRow(row), version: 0, width: textRowWidth)
      let status = try #require(
        cell.prose?.subviews.compactMap { $0 as? TranscriptRespondingView }.first)
      let label = try #require(status.subviews.compactMap { $0 as? UILabel }.first)
      let glyph = try #require(status.subviews.first { $0 is LoopingLayerHost })
      let originalHeight = status.frame.height
      #expect(status.isAccessibilityElement && status.accessibilityLabel == "Responding")
      #expect(glyph.frame.minX < label.frame.minX)
      row.text += " words"
      cell.show(textRow(row), version: 1, width: textRowWidth)
      #expect(status.superview === cell.prose && glyph.superview === status)

      var values = try #require(style.environment.values)
      values.dynamicTypeSize = .accessibility2
      values.layoutDirection = .rightToLeft
      style.environment.values = values
      style.refresh()
      cell.show(textRow(row), version: 1, width: textRowWidth)
      #expect(status.frame.height > originalHeight)
      #expect(glyph.frame.minX > label.frame.minX)

      row.isStreaming = false
      cell.show(
        textRow(row, decoration: .init(showsActions: true)), version: 2, width: textRowWidth)
      #expect(status.superview == nil)
      #expect(cell.prose?.subviews.contains { $0 is any UIContentView } == true)
    }

    @Test("Reusing a live answer for another message clears selection")
    func streamingReuse() throws {
      let width = textRowWidth
      let style = textRowStyle()
      let cell = TranscriptCollectionTextView(style: style)
      var first = TranscriptFixture.answer("first", "Selected")
      first.isStreaming = true
      cell.show(textRow(first), version: 0, width: width)
      let editor = try #require(cell.prose?.textView)
      editor.selectedRange = NSRange(location: 0, length: 4)
      var another = TranscriptFixture.answer("another", "Fresh")
      another.isStreaming = true
      cell.show(textRow(another), version: 0, width: width)
      #expect(cell.prose?.textView.selectedRange.length == 0)
      #expect(cell.prose?.textView.text == "Fresh")
    }

    @Test(
      "A realized streaming row switches renderer as its content changes, keeping its measured height"
    )
    func streamingCollectionTransitions() async throws {
      let conversation = collectionSession()
      let id = "a-last"
      let dataIndex = try #require(conversation.state.rows.firstIndex { $0.id == id })
      conversation.state.rows[dataIndex].isStreaming = true
      conversation.state.rows[dataIndex].text = ""
      let (window, controller) = try await screen(conversation)
      defer { window.close() }
      let index = try #require(controller.model.index(of: id))
      for (text, usesEditor) in [
        ("", false), ("A **live** reply", true),
        ("A table\n\n| A | B |\n|---|---|\n| x | y |", false),
        ("A [link](https://example.org) again.", true),
      ] {
        conversation.state.rows[dataIndex].text = text
        conversation.state.revision += 1
        await window.settle(.milliseconds(200))
        let host = try #require(controller.realizedHost(at: index))
        #expect(((host as? TranscriptCollectionTextView)?.prose != nil) == usesEditor)
        let height = try #require(controller.model.heights.measurement(of: id)?.height)
        #expect(abs(host.idealHeight(at: controller.model.width) - height) < 1)
      }
    }
  }
#endif
