#if os(macOS)
  import AppKit
#elseif os(iOS)
  import UIKit
#endif

#if os(macOS) || os(iOS)

  /// Selectable Markdown for task goals, review comments and streaming thoughts.
  final class TranscriptSecondaryProse: NSObject {
    private let environment: TranscriptTableEnvironment
    private let usesSecondaryColor: Bool
    private let currentPalette: () -> MessageTextPalette?
    private var memo: MarkdownRenderMemo?
    private var builder: MessageTextStreamBuilder?
    private var document: MessageTextDocument?
    private var source: String?
    #if os(macOS)
      private var view: MessageTextContentView?
    #else
      private var view: MessageTextSelectionView?
    #endif

    init(
      environment: TranscriptTableEnvironment, usesSecondaryColor: Bool = true,
      palette: @escaping () -> MessageTextPalette?
    ) {
      self.usesSecondaryColor = usesSecondaryColor
      self.environment = environment
      currentPalette = palette
    }

    convenience init(style: TranscriptNativeTextStyle) {
      self.init(environment: style.environment) {
        guard style.isEnabled, style.environment.values?.markdownOutputRendering == .rich else {
          return nil
        }
        return style.palette
      }
    }

    static func supports(_ blocks: [MarkdownBlock]) -> Bool {
      !blocks.isEmpty && blocks.allSatisfy(\.isTranscriptProse)
        && MarkdownBlock.inlineMath(in: blocks).isEmpty
        && MarkdownBlock.citedPaths(in: blocks).isEmpty
    }

    var textView: LoopingPlatformView? { view }

    func close() {
      memo = nil
      removeText()
    }

    private func removeText() {
      view?.removeFromSuperview()
      view = nil
      document = nil
      builder = nil
      source = nil
    }

    /// Returns nil for content that needs the full Markdown renderer.
    func show(
      _ text: String?, streaming: Bool, in parent: LoopingPlatformView, at origin: CGPoint,
      width: CGFloat
    ) -> CGFloat? {
      guard let text, width > 0, let palette = currentPalette() else {
        close()
        return nil
      }
      if palette.style != document?.palette.style { removeText() }
      guard let next = formatted(text, streaming: streaming, palette: palette) else {
        removeText()
        return nil
      }
      if let view, next === document, width == view.frame.width {
        view.frame.origin = origin
        return view.frame.height
      }
      let appends = streaming && source.map { text.hasPrefix($0) } == true
      #if os(macOS)
        let field = view ?? MessageTextContentView(document: next, isStreaming: streaming)
        if view == nil {
          field.openURL = { [weak environment] url in
            guard let values = environment?.values else { return }
            TranscriptTableTextCell.openURL(in: values)(url)
          }
          parent.addSubview(field)
          view = field
        }
        field.updateTranscript(next, streaming: streaming, appends: appends)
        let height = field.fittingSize(for: width, fillsWidth: true).height
      #else
        let field = view ?? MessageTextSelectionView(usingTextLayoutManager: true)
        if view == nil {
          field.configureForTranscript(delegate: self)
          field.linkTextAttributes = [
            .foregroundColor: palette.link, .underlineStyle: NSUnderlineStyle.single.rawValue,
          ]
          parent.addSubview(field)
          view = field
        }
        field.updateTranscript(next, replacing: document, appends: appends)
        let height = ceil(
          field.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
      #endif
      field.frame = CGRect(origin: origin, size: CGSize(width: width, height: height))
      document = next
      source = text
      return height
    }

    private func formatted(_ text: String, streaming: Bool, palette: MessageTextPalette)
      -> MessageTextDocument?
    {
      if let document, text == source, streaming == document.endsOpen { return document }
      let memo = self.memo ?? MarkdownRenderMemo()
      self.memo = memo
      let blocks = memo.blocks(for: text, isStreaming: streaming)
      guard Self.supports(blocks) else { return nil }
      let ink = usesSecondaryColor ? palette.secondaryProse : palette
      if streaming {
        let formatter = builder ?? MessageTextStreamBuilder(palette: ink)
        builder = formatter
        return formatter.document(blocks)
      }
      builder = nil
      var formatter = MessageTextBuilder(palette: ink)
      return formatter.document(blocks)
    }
  }
#endif

#if os(iOS)
  extension TranscriptSecondaryProse: UITextViewDelegate {
    func textView(
      _ textView: UITextView, primaryActionFor textItem: UITextItem,
      defaultAction: UIAction
    ) -> UIAction? {
      guard case .link(let url) = textItem.content else { return defaultAction }
      return UIAction { [weak self] _ in self?.environment.openLink(url) }
    }
  }
#endif
