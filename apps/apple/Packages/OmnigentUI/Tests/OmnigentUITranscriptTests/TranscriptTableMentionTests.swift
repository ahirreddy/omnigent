#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents

  extension TranscriptTableTextCellGapsTests {
    @Test("Mention chips preserve prompt wrapping and measure without creating an accessory view")
    func mentionChipWrap() throws {
      let environment = textCellEnvironment()
      let style = textCellStyle(environment)
      let text = "[Attached: Sources/app.swift]\n[Attached: docs/]\n[Attached: notes.txt]"
      let row = textCellRow(Row(id: "mentions", role: .user, text: text))
      let message = try #require(TranscriptTableTextMessage.make(row, ramp: style.ramp))
      let mentions = UserPrompt.parse(text).mentions
      let hosted = TranscriptTableAccessoryView.make(environment: environment)
      let native = TranscriptTableMentionChips(style: style)
      let cell = TranscriptTableTextCell(style: style)
      for width: CGFloat in [53, 83, 130, 173, 320] {
        hosted.show(.mentions(mentions), rowID: row.id, width: width)
        native.show(.mentions(mentions), rowID: row.id, width: width)
        #expect(native.idealSize.height == hosted.idealSize.height)
        let frames = native.subviews.map(\.frame)
        #expect(frames.count == mentions.count)
        #expect(ceil(frames.map(\.maxY).max() ?? 0) == hosted.idealSize.height)
        #expect(native.idealSize == TranscriptTableMentionChips.measure(mentions, width: width))
        #expect(native.subviews.allSatisfy { $0.frame.minX >= 0 && $0.frame.maxX <= width })
        cell.show(row, version: 0, width: width)
        #expect(cell.accessoryViews.first is TranscriptTableMentionChips)
        let height = TranscriptTableTextCell.measuredHeight(
          of: message, style: style, width: width, blockHeight: { _, _, _ in 0 },
          accessorySize: { _, _, _ in
            Issue.record("An ordinary offscreen mention should measure directly")
            return .zero
          })
        #expect(height == cell.idealHeight)
      }
    }

    @Test("Transcript mention reuse updates full tooltips and the combined VoiceOver label")
    func mentionChipReuse() throws {
      let environment = textCellEnvironment()
      let native = TranscriptTableMentionChips(style: textCellStyle(environment))
      let window = OffscreenWindow(NSView(), width: 240, height: 120)
      defer { window.close() }
      window.host.addSubview(native)
      let path = "Sources/Workspace/Navigation/ConversationController.swift"
      let mentions = [
        UserPrompt.Mention(path: path, isFolder: false), .init(path: "docs", isFolder: true),
      ]
      native.show(.mentions(mentions), rowID: "first", width: 85)
      native.frame = CGRect(origin: .zero, size: native.idealSize)
      window.settle()
      let first = try #require(native.subviews.first)
      let second = try #require(native.subviews.last)
      #expect(first.toolTip == path && second.toolTip == "docs")
      #expect(second.frame.minY > first.frame.minY)
      #expect(native.accessibilityLabel() == "Attached \(path), docs")
      #expect(native.isAccessibilityElement() && !first.isAccessibilityElement())
      #expect(!first.acceptsFirstResponder)
      let replacement = UserPrompt.Mention(path: "tests", isFolder: true)
      native.show(.mentions([replacement]), rowID: "second", width: 220)
      #expect(native.subviews.count == 1 && native.subviews.first === first)
      #expect(first.toolTip == "tests" && native.accessibilityLabel() == "Attached tests")
    }

    @Test("Mentions retain system text and layout behavior for bold, enlarged, and RTL settings")
    func mentionChipAccessibilitySettings() {
      let accessory = TranscriptTableAccessory.mentions([.init(path: "docs", isFolder: true)])
      for change: (inout NativeViewContext) -> Void in [
        { $0.legibilityWeight = .bold }, { $0.dynamicTypeSize = .init(scale: 33.0 / 17) },
        { $0.layoutDirection = .rightToLeft },
      ] {
        let style = textCellStyle(textCellEnvironment(change))
        #expect(TranscriptTableAccessoryRenderer(accessory, style: style, width: 140) == .hosted)
      }
    }
  }
#endif
