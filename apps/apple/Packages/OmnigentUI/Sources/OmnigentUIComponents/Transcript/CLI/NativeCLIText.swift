import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Standalone CLI blocks share the transcript cells’ width-keyed TextKit documents.
final class NativeCLIText: NativeLayoutView {
  let markdown = MarkdownRenderMemo()
  private var stream = MarkdownStream(convert: SourceTinting.spans)
  private let run = NativeMessageRun(frame: .zero)
  private var context = NativeViewContext()
  private var spec = CLITextSpec.plain("")
  private var style: CLITextStyle?
  private var palette: MessageTextPalette?
  private var visible: CLITextDocument?
  var onMore: (@MainActor (String) -> Void)?
  private var overlays: [NativeView] = []

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(run)
  }

  convenience init(_ spec: CLITextSpec, in context: NativeViewContext) {
    self.init(frame: .zero)
    show(spec, in: context)
  }

  func show(_ source: CLISourceText, in context: NativeViewContext) {
    let spans: [SourceTinting.Span]
    if !source.tintsMarkdown {
      spans = []
    } else if source.isStreaming {
      spans = stream.elements(for: source.text)
    } else {
      spans = SourceTintCache.shared.spans(for: source.text)
    }
    let raw = source.isStreaming ? source.text + CLICursor.glyph : source.text
    show(
      .source(
        raw, spans + source.referenceSpans, context.cliPalette[keyPath: source.color],
        source.command), in: context)
  }

  func show(_ spec: CLITextSpec, in context: NativeViewContext) {
    self.spec = spec
    self.context = context
    #if os(macOS)
      let scale: CGFloat = 1
    #else
      let scale = context.bodyScale
    #endif
    style = CLITextStyle(
      points: CGFloat(context.transcriptAppearance.fontSize) * scale,
      scale: max(1, context.displayScale), palette: context.cliPalette,
      promptCommands: context.promptCommands, commandTint: SRGB(context.controlAccent))
    palette = MessageTextPalette(MessageTextStyle(environment: context, code: MessageCodeFont()))
    invalidateMeasurement()
  }

  private func document(width: CGFloat) -> CLITextDocument? {
    guard let style, let palette, width > 0 else { return nil }
    return CLITextDocuments.shared.document(
      for: CLITextKey(spec: spec, style: style, width: width), palette: palette)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? Theme.transcriptWidth
    return CGSize(width: width, height: document(width: width)?.height ?? 0)
  }

  private func addMore(_ identifier: String, frame: CGRect, document: CLITextDocument) {
    guard identifier.hasPrefix(CLITextDecoration.morePrefix),
      let title = document.regionLabels[identifier], onMore != nil
    else { return }
    let key = String(identifier.dropFirst(CLITextDecoration.morePrefix.count))
    let hitArea = NativeView(frame: .zero)
    let target = PressableContent(hitArea, label: title, in: context) { [weak self] in
      self?.onMore?(key)
    }
    target.button.identify("cli-more-\(key)")
    target.place(in: frame)
    addSubview(target)
    overlays.append(target)
  }

  override func arrange(in rect: CGRect) {
    guard let document = document(width: rect.width), let style else { return }
    run.place(in: rect)
    run.show(
      document.text, fillsWidth: true, copyFileCitation: context.copyFileCitation,
      openURL: context.openURL)
    guard visible !== document else { return }
    visible = document
    for view in overlays { view.removeFromSuperview() }
    overlays.removeAll(keepingCapacity: true)
    for decoration in document.decorations {
      switch decoration {
      case .fill(let frame, let color, let opacity):
        let view = NativeView(frame: frame)
        #if os(macOS)
          view.wantsLayer = true
          view.layer?.backgroundColor = color.platformColor.withAlphaComponent(opacity).cgColor
          addSubview(view, positioned: .below, relativeTo: run)
        #else
          view.isUserInteractionEnabled = false
          view.backgroundColor = color.platformColor.withAlphaComponent(opacity)
          insertSubview(view, belowSubview: run)
        #endif
        overlays.append(view)
      case .markers(let glyph, let frame, let color):
        let metrics = style.metrics
        let lines = max(1, Int(ceil(frame.height / metrics.pitch)))
        let marker = contentLabel("", font: metrics.font())
        let text = CLITextBuilder.glyphs(glyph, lines: lines, color: color, style: style)
        #if os(macOS)
          marker.attributedStringValue = text
        #else
          marker.attributedText = text
          marker.isAccessibilityElement = false
        #endif
        marker.place(in: frame)
        addSubview(marker)
        overlays.append(marker)
      case .region(let frame, let identifier):
        addMore(identifier, frame: frame, document: document)
      }
    }
    for overflow in document.overflows {
      addOverflow(overflow, palette: document.text.palette)
    }
  }

  private func addOverflow(_ overflow: CLITextOverflow, palette: MessageTextPalette) {
    #if os(macOS)
      let view = MessageTextOverflowView(
        text: overflow.text, palette: palette, trailingPadding: 0,
        minimumWidth: overflow.contentWidth)
      view.copyFileCitation = context.copyFileCitation
      view.textView.delegate = self
      view.place(in: overflow.frame)
      view.fit()
      let surface = view.textView
    #else
      let view = UIScrollView(frame: overflow.frame)
      let size = CGSize(width: overflow.contentWidth, height: overflow.frame.height)
      let surface = MessageTextSelectionView(usingTextLayoutManager: true)
      surface.frame = CGRect(origin: .zero, size: size)
      surface.isEditable = false
      surface.backgroundColor = .clear
      surface.isScrollEnabled = false
      surface.textContainer.lineFragmentPadding = 0
      surface.textContainerInset = .zero
      surface.attributedText = overflow.text
      surface.delegate = run
      view.contentSize = size
      view.addSubview(surface)
    #endif
    for case .fill(let frame, let color, let opacity) in overflow.rules {
      let rule = CALayer()
      rule.frame = frame
      rule.backgroundColor = color.platformColor.withAlphaComponent(opacity).cgColor
      #if os(macOS)
        surface.wantsLayer = true
        surface.layer?.addSublayer(rule)
      #else
        surface.layer.addSublayer(rule)
      #endif
    }
    addSubview(view)
    overlays.append(view)
  }
}

#if os(macOS)
  extension NativeCLIText: NSTextViewDelegate {
    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
      guard let url = link as? URL ?? (link as? String).flatMap(URL.init(string:)) else {
        return false
      }
      context.openURL(url)
      return true
    }
  }
#endif
