#if os(iOS)
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor
  @Suite(.serialized)
  struct MobileBoundedCodeBlockTests {
    final class Result {
      private let call: Row
      private let context: NativeViewContext
      private var revision: UInt64 = 0
      let view = TableTranscriptView(frame: .zero)
      var text: String {
        didSet { update() }
      }

      init(_ text: String, call: Row, context: NativeViewContext) {
        self.text = text
        self.call = call
        self.context = context
        update()
      }

      private func update() {
        let result = TranscriptFixture.toolResult("result", callID: call.id, output: text)
        var state = ConversationViewState(header: TranscriptFixture.header, rows: [call, result])
        revision += 1
        state.revision = revision
        TranscriptView(state: state).update(view, in: context)
      }
    }

    @Test func expandedToolKeepsRawSelectionAndBothScrollAxes() async throws {
      let domain = UUID().uuidString
      let defaults = try #require(UserDefaults(suiteName: domain))
      defer { defaults.removePersistentDomain(forName: domain) }
      defaults.set(true, forKey: codeBlockWordWrapKey)
      let context = NativeViewContext().setting(\.settingsDefaults, defaults)
      let args =
        "{\"items\":[" + Array(repeating: "{\"name\":\"sample\"}", count: 14).joined(separator: ",")
        + "]}"
      let call = TranscriptFixture.toolCall(
        "bounded", title: "Inspect",
        details: [.init(id: "arguments", title: "Arguments", text: args, isCode: true)])
      let first = "🐈\te\u{301} " + String(repeating: "long line ", count: 44)
      let output = Result(
        ([first] + (1...72).map { "row \($0)" }).joined(separator: "\r\n") + "\n", call: call,
        context: context)
      let screen = try InProcessWindow(view: output.view, width: 390, height: 1150)
      defer { screen.close() }
      await screen.settle()
      try await screen.activate("tool-toggle-bounded")
      let panels = screen.views(MobileBoundedCodeBlock.Panel.self)
      try #require(panels.count == 2)
      let block = try #require(panels.first { $0.text.text == output.text })
      let input = try #require(panels.first { $0 !== block })
      let buttons = try #require(
        screen.views(MessageTextCodeControls.self).first { $0.isDescendant(of: block) })
      let text = block.text
      #expect(input.text.text.contains("\"name\""))
      #expect(
        input.bounds.height < block.bounds.height && block.bounds.height < text.contentSize.height)
      #expect(!text.isEditable && text.isSelectable)
      #expect(
        text.accessibilityLabel == "Code"
          && buttons.downloadButton.accessibilityLabel == "Download code")
      #expect(buttons.wrapButton.accessibilityTraits.contains(.selected))
      buttons.wrapButton.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      #expect(!defaults.bool(forKey: codeBlockWordWrapKey))
      #expect(block.sideways.contentSize.width > block.sideways.bounds.width * 2)
      #expect(!buttons.wrapButton.accessibilityTraits.contains(.selected))
      try await checkSelection(in: block, buttons: buttons, output: output, screen: screen)
    }

    private func checkSelection(
      in block: MobileBoundedCodeBlock.Panel, buttons: MessageTextCodeControls,
      output: Result, screen: InProcessWindow
    ) async throws {
      let text = block.text
      let selected = NSRange(location: 0, length: 2)
      #expect(text.becomeFirstResponder())
      text.selectedRange = selected
      #expect(
        UIApplication.shared.sendAction(
          #selector(UITextView.copy(_:)), to: nil, from: nil, for: nil))
      #expect(UIPasteboard.general.string == "🐈")
      block.sideways.setContentOffset(CGPoint(x: 85, y: 0), animated: false)
      text.setContentOffset(CGPoint(x: 0, y: 80), animated: false)
      output.text += "latest"
      await screen.settle()
      #expect(screen.views(MobileBoundedCodeBlock.Panel.self).contains { $0 === block })
      #expect(text.text == output.text && text.selectedRange == selected && text.isFirstResponder)
      #expect(abs(block.sideways.contentOffset.x - 85) < 1 && abs(text.contentOffset.y - 80) < 1)
      buttons.copyButton.sendActions(for: .primaryActionTriggered)
      #expect(UIPasteboard.general.string == output.text)
      #expect(buttons.copyButton.accessibilityLabel == "Copied")
      buttons.wrapButton.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      #expect(block.sideways.contentOffset.x == 0 && text.selectedRange == selected)
      output.text = "replacement\nresult"
      await screen.settle()
      #expect(
        text.selectedRange.length == 0 && buttons.copyButton.accessibilityLabel == "Copy code")
    }

    /// Files may hand its picker to a system scene as soon as UIKit presents it.
    private final class ExportHost: UIViewController {
      var picker: UIDocumentPickerViewController?

      override func present(
        _ controller: UIViewController, animated: Bool, completion: (() -> Void)? = nil
      ) {
        picker = controller as? UIDocumentPickerViewController
        super.present(controller, animated: animated, completion: completion)
      }
    }

    @Test func shortBlockFitsItsLinesAndMirrorsItsHeader() async throws {
      let host = ExportHost()
      let context = NativeViewContext().setting(\.layoutDirection, .rightToLeft)
      let view = CodeBlockView(code: "let n = 1\n", language: "swift", maxLines: 12).makeView(
        in: context)
      host.view = NativeStack(views: [view])
      let screen = try InProcessWindow(controller: host, width: 320, height: 600)
      defer { screen.close() }
      await screen.settle()
      let panel = try #require(screen.views(MobileBoundedCodeBlock.Panel.self).first)
      let buttons = try #require(screen.views(MessageTextCodeControls.self).first)
      #expect(panel.bounds.height < 200 && panel.bounds.height > buttons.bounds.height)
      #expect(buttons.copyButton.frame.maxX <= buttons.downloadButton.frame.minX)
      #expect(buttons.downloadButton.frame.maxX <= buttons.wrapButton.frame.minX)
      #expect(
        panel.text.text.hasSuffix("\n") && panel.text.textContainerInset.top == Theme.Spacing.large)
      #expect(panel.text.textStorage.length == "let n = 1\n".utf16.count)
      let storage = panel.text.textStorage
      let keyword =
        unsafe storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor
      let name = unsafe storage.attribute(.foregroundColor, at: 4, effectiveRange: nil) as? UIColor
      #expect(keyword != nil && name != nil && keyword != name)
      buttons.downloadButton.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      let picker = try #require(host.picker)
      let url = try #require((picker.delegate as? MessageTextExportFile)?.url)
      #expect(url.lastPathComponent == "snippet.swift")
      #expect(try String(contentsOf: url, encoding: .utf8) == panel.text.text)
      picker.delegate?.documentPickerWasCancelled?(picker)
      #expect(!FileManager.default.fileExists(atPath: url.path))

    }
  }
#endif
