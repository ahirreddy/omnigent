#if os(iOS)
  import UIKit

  /// Read-only code acquires UIKit's native selection and link handling on the first touch.
  enum MobileCodeSelection {
    static func editor(
      in frame: CGRect, source: NSAttributedString, lineBreakMode: NSLineBreakMode = .byClipping
    ) -> UITextView {
      let view = UITextView(frame: frame)
      view.backgroundColor = .clear
      view.isEditable = false
      view.isScrollEnabled = false
      view.isSelectable = true
      view.textContainerInset = .zero
      view.textContainer.lineFragmentPadding = 0
      view.textContainer.maximumNumberOfLines = 1
      view.textContainer.lineBreakMode = lineBreakMode
      view.attributedText = source
      return view
    }
  }

  final class MobileSourceCell: UICollectionViewCell, UITextViewDelegate {
    private let source = SourceLabel()
    private let label = UILabel()
    private var marker: UIButton?
    private(set) var editor: UITextView?
    private var gutter: CGFloat = 0
    private var number: UInt64?
    var commentMarks: [SourceCommentMark] = []
    var showComment: ((String) -> Void)?
    var openComment: (() -> Void)?
    var reviewActions: (() -> [UIMenuElement])?
    var focus: ((MobileSourceCell) -> Void)?

    override init(frame: CGRect) {
      super.init(frame: frame)
      isAccessibilityElement = false
      label.textAlignment = .right
      label.isAccessibilityElement = false
      source.lineBreakMode = .byClipping
      source.owner = self
      contentView.addSubview(label)
      contentView.addSubview(source)
    }

    @available(*, unavailable) required init?(coder: NSCoder) {
      fatalError("init(coder:) is unavailable")
    }

    func show(
      _ value: NSAttributedString, number: UInt64, gutter: CGFloat, gutterFont: UIFont,
      commentCount: Int
    ) {
      if self.number != number || source.attributedText?.string != value.string { endSelection() }
      self.number = number
      self.gutter = gutter
      label.text = String(number)
      label.font = gutterFont
      label.textColor = commentCount == 0 ? .tertiaryLabel : .secondaryLabel
      updateMarker(count: commentCount, number: number)
      if source.attributedText != value {
        source.attributedText = value
        if let editor {
          let selection = editor.selectedRange
          editor.attributedText = value
          editor.selectedRange = selection
        }
      }
      source.accessibilityIdentifier = "workspace.code.line.\(number)"
      source.accessibilityLabel = value.string
      setNeedsLayout()
    }

    private func updateMarker(count: Int, number: UInt64) {
      guard count > 0 else {
        marker?.removeFromSuperview()
        marker = nil
        return
      }
      let button = marker ?? UIButton(type: .system)
      if marker == nil {
        button.setImage(
          UIImage(
            systemName: "text.bubble.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 9)), for: .normal)
        button.contentHorizontalAlignment = .left
        button.addAction(
          UIAction { [weak self] _ in self?.openComment?() }, for: .primaryActionTriggered)
        marker = button
        contentView.addSubview(button)
      }
      button.accessibilityLabel = "\(count) comments on line \(number)"
      button.accessibilityIdentifier = "workspace.code.comment.\(number)"
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let bounds = contentView.bounds
      let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
      label.frame = CGRect(
        x: rtl ? bounds.width - gutter + 10 : 0, y: 0, width: gutter - 10, height: bounds.height)
      marker?.frame = CGRect(
        x: rtl ? bounds.width - gutter + 4 : 0, y: 0, width: gutter - 4, height: bounds.height)
      source.frame = CGRect(
        x: rtl ? 0 : gutter, y: 0, width: max(0, bounds.width - gutter), height: bounds.height)
      editor?.frame = editorFrame
    }

    private var editorFrame: CGRect {
      let height = ceil(source.font.lineHeight)
      return CGRect(
        x: source.frame.minX, y: floor((bounds.height - height) / 2), width: source.frame.width,
        height: height)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      if event?.type == .touches, editor == nil, source.frame.contains(point) {
        _ = beginSelection()
      }
      return super.hitTest(point, with: event)
    }

    fileprivate func beginSelection() -> UITextView {
      if let editor { return editor }
      focus?(self)
      let editor = MobileCodeSelection.editor(
        in: editorFrame, source: source.attributedText ?? NSAttributedString())
      editor.delegate = self
      editor.linkTextAttributes = [:]
      editor.accessibilityIdentifier = source.accessibilityIdentifier
      contentView.addSubview(editor)
      source.isHidden = true
      self.editor = editor
      return editor
    }

    func endSelection() {
      editor?.removeFromSuperview()
      editor = nil
      source.isHidden = false
    }

    func textView(
      _ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction
    ) -> UIAction? {
      guard case .link(let url) = textItem.content else { return defaultAction }
      return linkAction(url, range: textItem.range, in: textView)
    }

    func linkAction(_ url: URL, range: NSRange, in sender: UITextView) -> UIAction? {
      guard let id = comment(for: url, range: range, in: sender) else { return nil }
      return UIAction { [weak self, weak sender] _ in
        guard let self, let sender, comment(for: url, range: range, in: sender) == id else {
          return
        }
        showComment?(id)
      }
    }

    private func comment(for url: URL, range: NSRange, in sender: UITextView) -> String? {
      guard editor === sender, let source = sender.attributedText,
        range.location >= 0, range.location < source.length, range.length > 0,
        range.length <= source.length - range.location,
        unsafe source.attribute(.link, at: range.location, effectiveRange: nil) as? URL == url
      else { return nil }
      return SourceCommentMark.comment(for: url, in: commentMarks)
    }

    func textView(
      _ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
      UIMenu(children: suggestedActions + (reviewActions?() ?? []))
    }

    private final class SourceLabel: UILabel {
      weak var owner: MobileSourceCell?

      override func accessibilityActivate() -> Bool {
        guard let editor = owner?.beginSelection() else { return false }
        editor.becomeFirstResponder()
        editor.selectAll(nil)
        unsafe UIAccessibility.post(notification: .layoutChanged, argument: editor)
        return true
      }
    }
  }
#endif
