import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A multiline field shared by card edits and new comments.
final class CommentDraft: WorkspaceSurface {
  #if os(macOS)
    private let field: WorkspaceInput
  #else
    private let field = UITextView()
    private let prompt: WorkspaceLabel
  #endif
  var changed: (() -> Void)?
  var send: (() -> Void)?
  var cancel: (() -> Void)?
  private let minimumLines: CGFloat

  init(_ placeholder: String, id: String, lines: CGFloat) {
    minimumLines = lines
    #if os(macOS)
      field = WorkspaceInput(placeholder, id: id)
    #else
      prompt = WorkspaceLabel(placeholder, style: .small, secondary: true, lines: 1)
    #endif
    super.init(frame: .zero)
    addSubview(field)
    #if os(macOS)
      field.font = WorkspaceTextStyle.body.font
      field.maximumNumberOfLines = 8
      field.cell?.usesSingleLineMode = false
      field.cell?.wraps = true
      field.cell?.isScrollable = false
      field.changed = { [weak self] _ in self?.edited() }
      field.submitted = { [weak self] in self?.send?() }
      field.escaped = { [weak self] in self?.cancel?() }
    #else
      field.font = .preferredFont(forTextStyle: .body)
      field.adjustsFontForContentSizeCategory = true
      field.identify(id, label: placeholder)
      field.delegate = self
      field.layer.cornerRadius = 8
      field.backgroundColor = .secondarySystemFill
      prompt.isUserInteractionEnabled = false
      addSubview(prompt)
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  var value: String {
    get {
      #if os(macOS)
        field.value
      #else
        field.text
      #endif
    }
    set {
      guard newValue != value else { return }
      #if os(macOS)
        field.value = newValue
      #else
        field.text = newValue
      #endif
      edited()
    }
  }

  var trimmed: String { value.trimmingCharacters(in: .whitespacesAndNewlines) }

  func focus() {
    #if os(macOS)
      field.focus()
      (field.currentEditor() as? NSTextView)?.selectedRange = NSRange(
        location: value.utf16.count, length: 0)
    #else
      field.becomeFirstResponder()
    #endif
  }

  private func edited() {
    #if os(iOS)
      prompt.isHidden = !value.isEmpty
    #endif
    changed?()
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = max(1, limit.width ?? bounds.width)
    #if os(macOS)
      let line = ceil(WorkspaceTextStyle.body.font.boundingRectForFont.height)
      let height = field.contentSizeThatFits(width: width).height
    #else
      let line = ceil(field.font?.lineHeight ?? 20)
      let height = field.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
    #endif
    return CGSize(width: width, height: min(line * 8 + 12, max(height, line * minimumLines + 12)))
  }

  override func placeContents() {
    field.place(in: bounds)
    #if os(iOS)
      prompt.place(x: 6, y: 8, width: bounds.width - 12, height: prompt.intrinsicContentSize.height)
    #endif
  }
}

#if os(iOS)
  extension CommentDraft: UITextViewDelegate {
    func textViewDidChange(_ textView: UITextView) { edited() }
  }
#endif
