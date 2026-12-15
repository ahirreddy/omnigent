import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A cell's Markdown stays styled until its native text field takes keyboard focus.
final class MarkdownTableCell: WorkspaceSurface {
  private let label = WorkspaceLabel()
  private let button = WorkspaceButton("", iconOnly: true)
  private(set) var field: WorkspaceInput?
  private var displayed: String?
  private var query: String?
  var activate: (() -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      wantsLayer = true
      layer?.borderWidth = 0.5
      layer?.borderColor = NSColor.separatorColor.cgColor
      button.isTransparent = true
      label.setAccessibilityElement(false)
    #else
      layer.borderWidth = 0.5
      layer.borderColor = UIColor.separator.cgColor
      label.isAccessibilityElement = false
    #endif
    addSubview(label)
    addSubview(button)
    button.invoke = { [weak self] in self?.activate?() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(
    _ cell: MarkdownTableSource.Cell, table: MarkdownTableSource,
    query: String?, context: NativeViewContext
  ) {
    use(context)
    let value = table.text(at: cell)
    let name = "Row \(cell.row + 1), column \(cell.column + 1)"
    button.identify(
      "workspace.editor.table.\(cell.row).\(cell.column)",
      label: name + (value.isEmpty ? "" : ", " + value))
    button.isEnabled = context.isEnabled
    if displayed != value || self.query != query {
      displayed = value
      self.query = query
      let inline = FilePreviewView.inlineMarkdown(value)
      let text = query.map { WorkspaceMarkdownFind.highlighting(inline, query: $0) } ?? inline
      #if os(macOS)
        label.font = cell.row == 0 ? WorkspaceTextStyle.heading.font : WorkspaceTextStyle.body.font
        label.attributedStringValue = NSAttributedString(text)
      #else
        label.font = cell.row == 0 ? WorkspaceTextStyle.heading.font : WorkspaceTextStyle.body.font
        label.attributedText = NSAttributedString(text)
      #endif
    }
    switch table.alignment(of: cell.column) {
    case .center: label.align(.center)
    case .right: label.align(rtl ? .left : .right)
    default: label.align(rtl ? .right : .left)
    }
  }

  func begin(value: String) -> WorkspaceInput {
    let input = WorkspaceInput("", label: buttonLabel)
    #if os(macOS)
      input.isBordered = false
      input.drawsBackground = false
      input.focusRingType = .none
    #else
      input.borderStyle = .none
    #endif
    input.value = value
    label.isHidden = true
    button.isHidden = true
    field = input
    addSubview(input)
    requestLayout()
    return input
  }

  private var buttonLabel: String {
    #if os(macOS)
      button.accessibilityLabel() ?? ""
    #else
      button.accessibilityLabel ?? ""
    #endif
  }

  func end() {
    field?.ended = nil
    field?.removeFromSuperview()
    field = nil
    label.isHidden = false
    button.isHidden = false
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? bounds.width
    let height = field?.intrinsicContentSize.height ?? label.height(for: max(1, width - 12))
    return CGSize(width: width, height: max(31, height + 12))
  }

  override func placeContents() {
    button.place(in: bounds)
    let rect = bounds.insetBy(dx: 6, dy: 6)
    label.place(in: rect)
    field?.place(in: rect)
  }
}
