#if os(iOS)
  import SwiftUI
  import UIKit

  final class MobilePatchSelection {
    weak var active: MobilePatchLineView?

    func focus(_ row: MobilePatchLineView) {
      if active !== row { active?.endSelection() }
      active = row
    }
  }

  struct MobileDiffLineFace: UIViewRepresentable {
    let line: PatchLineFace
    let highlight: Range<Int>?
    let review: PatchLineReview?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.layoutDirection) private var direction
    @Environment(\.patchSelection) private var selection

    func makeUIView(context: Context) -> MobilePatchLineView { MobilePatchLineView() }

    func updateUIView(_ view: MobilePatchLineView, context: Context) {
      view.selection = selection
      view.updateReview(review)
      view.show(line, highlight: highlight, scheme: scheme, rightToLeft: direction == .rightToLeft)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: MobilePatchLineView, context: Context)
      -> CGSize?
    {
      line.size(proposal, natural: uiView.naturalWidth)
    }
  }

  extension EnvironmentValues {
    @Entry var patchSelection: MobilePatchSelection?
  }

  final class MobilePatchLineView: UIView {
    weak var selection: MobilePatchSelection?
    private(set) var editor: UITextView?
    private var source = NSAttributedString(string: "")
    private var line: PatchLineFace?
    private var highlight: Range<Int>?
    private var scheme: ColorScheme?
    private var rightToLeft = false
    private var bodyFont: UIFont?
    private var gutterFont = UIFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    private var gutterBackground = UIColor.clear
    private var codeWidth: CGFloat = 0
    private var review: PatchLineReview?
    private var reviewButton: UIButton?
    private lazy var sourceElement = SourceElement(accessibilityContainer: self)
    private static let endMark = UIImage(systemName: "return")?.withTintColor(
      .systemRed, renderingMode: .alwaysOriginal)

    var naturalWidth: CGFloat {
      (line?.codeOffset ?? 0) + codeWidth + (line?.missingNewline == true ? 16 : 0) + 16
    }

    override init(frame: CGRect) {
      super.init(frame: frame)
      isOpaque = false
      isAccessibilityElement = false
      contentMode = .redraw
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func updateReview(_ value: PatchLineReview?) {
      review = value
      if let value {
        let button = reviewButton ?? makeReviewButton()
        button.accessibilityLabel = value.label
        button.accessibilityHint = "Comment on this line"
        button.backgroundColor = value.selected ? tintColor.withAlphaComponent(0.18) : .clear
      } else if let button = reviewButton {
        button.removeFromSuperview()
        reviewButton = nil
      }
      setNeedsLayout()
    }

    private func makeReviewButton() -> UIButton {
      let button = UIButton(type: .custom)
      button.addAction(
        UIAction { [weak self] _ in self?.review?.choose() }, for: .primaryActionTriggered)
      addSubview(button)
      reviewButton = button
      return button
    }

    func show(_ line: PatchLineFace, highlight: Range<Int>?, scheme: ColorScheme, rightToLeft: Bool)
    {
      let font = CodeTypography.shared.nativeFont(size: 12)
      let gutter = CodeTypography.shared.nativeFont(size: 11)
      guard
        self.line != line || self.highlight != highlight || self.scheme != scheme
          || self.rightToLeft != rightToLeft || bodyFont != font || gutterFont != gutter
      else { return }
      if self.line != line { endSelection() }
      self.line = line
      self.highlight = highlight
      self.scheme = scheme
      self.rightToLeft = rightToLeft
      bodyFont = font
      gutterFont = gutter
      backgroundColor = UIColor(WorkspaceTheme.lineBackground(line.kind, scheme))
      gutterBackground = UIColor(WorkspaceTheme.gutterBackground(scheme))
      let value = line.attributedSource(highlight: highlight, font: font, scheme: scheme)
      let styled = NSMutableAttributedString(attributedString: value)
      let paragraph = NSMutableParagraphStyle()
      paragraph.lineBreakMode = .byTruncatingTail
      paragraph.alignment = rightToLeft ? .right : .left
      styled.addAttribute(
        .paragraphStyle, value: paragraph, range: NSRange(location: 0, length: value.length))
      source = styled
      if let editor {
        let range = editor.selectedRange
        editor.attributedText = source
        editor.selectedRange = range
      }
      sourceElement.accessibilityLabel = source.string
      sourceElement.accessibilityValue = line.missingNewline ? "No newline at end of file" : nil
      codeWidth = ceil(value.size().width) + 4
      setNeedsLayout()
      setNeedsDisplay()
    }

    private var codeFrame: CGRect {
      guard let line, let font = bodyFont else { return .zero }
      let height = ceil(font.lineHeight) + 1
      return CGRect(
        x: rightToLeft ? 0 : line.codeOffset, y: floor((bounds.height - height) / 2),
        width: max(0, bounds.width - line.codeOffset), height: height)
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      editor?.frame = codeFrame
      let width = review?.gutter ?? 0
      reviewButton?.frame = CGRect(
        x: rightToLeft ? bounds.width - width : 0, y: 0, width: width, height: bounds.height)
      sourceElement.accessibilityFrameInContainerSpace = codeFrame
      var elements: [NSObject] = []
      if let reviewButton { elements.append(reviewButton) }
      if let editor {
        elements.append(editor)
      } else if line?.kind != nil {
        elements.append(sourceElement)
      }
      accessibilityElements = elements
    }

    override func draw(_ rect: CGRect) {
      guard let line, let font = bodyFont else { return }
      gutterBackground.setFill()
      UIRectFill(line.gutterRect(in: bounds, rightToLeft: rightToLeft))
      line.drawGutter(in: bounds, rightToLeft: rightToLeft, body: font, gutter: gutterFont)
      if editor == nil { source.draw(in: codeFrame) }
      if line.missingNewline {
        let start = line.codeOffset + codeWidth + 4
        Self.endMark?.draw(
          in: CGRect(
            x: rightToLeft ? bounds.width - start - 10 : start, y: floor(bounds.midY - 5),
            width: 10, height: 10))
      }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      if event?.type == .touches, codeFrame.contains(point), line?.kind != nil, editor == nil {
        _ = beginSelection()
      }
      return super.hitTest(point, with: event)
    }

    /// Install the standard text interaction before UIKit delivers the originating touch.
    fileprivate func beginSelection() -> UITextView {
      if let editor { return editor }
      selection?.focus(self)
      let view = UITextView(frame: codeFrame)
      view.backgroundColor = .clear
      view.isEditable = false
      view.isScrollEnabled = false
      view.isSelectable = true
      view.textContainerInset = .zero
      view.textContainer.lineFragmentPadding = 0
      view.textContainer.maximumNumberOfLines = 1
      view.textContainer.lineBreakMode = .byTruncatingTail
      view.attributedText = source
      addSubview(view)
      editor = view
      setNeedsLayout()
      setNeedsDisplay()
      return view
    }

    func endSelection() {
      guard let editor else { return }
      editor.removeFromSuperview()
      self.editor = nil
      setNeedsLayout()
      setNeedsDisplay()
    }

    private final class SourceElement: UIAccessibilityElement {
      override func accessibilityActivate() -> Bool {
        guard let row = accessibilityContainer as? MobilePatchLineView else { return false }
        let editor = row.beginSelection()
        editor.becomeFirstResponder()
        editor.selectAll(nil)
        // The notification carries the mounted native text control for VoiceOver focus.
        unsafe UIAccessibility.post(notification: .layoutChanged, argument: editor)
        return true
      }
      override var accessibilityTraits: UIAccessibilityTraits {
        get { .staticText }
        set {}
      }
    }
  }
#endif
