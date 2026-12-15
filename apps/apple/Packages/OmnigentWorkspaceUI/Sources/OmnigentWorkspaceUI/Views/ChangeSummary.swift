import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Keeps status counts together and wraps whole counts at narrow widths.
final class ChangeSummary: WorkspaceSurface {
  private let title = WorkspaceLabel(style: .small, secondary: true, lines: 1)
  private let badges = ["plus.square", "pencil.line", "minus.square"].map { symbol in
    let image = WorkspaceSymbol()
    image.show(symbol: symbol)
    return (image, WorkspaceLabel(style: .caption, secondary: true, lines: 1))
  }
  private let added = WorkspaceLabel(style: .caption, lines: 1)
  private let removed = WorkspaceLabel(style: .caption, lines: 1)

  override init(frame: CGRect) {
    super.init(frame: frame)
    added.textColor = .systemGreen
    removed.textColor = .systemRed
    for label in [title, added, removed] { addSubview(label) }
    #if os(macOS)
      title.font = .systemFont(ofSize: 12, weight: .semibold)
      added.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
      removed.font = added.font
    #else
      title.font = .preferredFont(forTextStyle: .subheadline)
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(_ totals: ChangeTotals, context: NativeViewContext) {
    use(context)
    title.value = "\(totals.files) changed"
    let counts = [totals.created, totals.modified, totals.deleted]
    let names = ["created", "modified", "deleted"]
    for (index, pair) in badges.enumerated() {
      let value = counts[index]
      let (icon, label) = pair
      label.value = value == 0 ? "" : String(value)
      label.identify(nil, label: "\(value) \(names[index])")
      display(icon, when: value > 0)
      display(label, when: value > 0)
    }
    added.value = "+\(totals.linesAdded)"
    removed.value = "-\(totals.linesRemoved)"
  }

  func height(for width: CGFloat) -> CGFloat { arrange(width, placing: false) }

  override func placeContents() { _ = arrange(bounds.width, placing: true) }

  private func arrange(_ width: CGFloat, placing: Bool) -> CGFloat {
    let height = max(16, ceil(title.intrinsicContentSize.height))
    let end = width - 10
    var leading: CGFloat = 10
    var top: CGFloat = 6
    func fit(_ size: CGFloat) {
      if leading > 10, leading + size > end {
        top += height + 4
        leading = 10
      }
    }
    func place(_ child: NativeView, _ span: CGFloat) {
      if placing {
        position(child, leading: leading, top: top, width: min(end - leading, span), height: height)
      }
      leading += span
    }
    place(title, title.intrinsicContentSize.width)
    leading += 10
    for (icon, label) in badges where !label.value.isEmpty {
      let size = label.intrinsicContentSize.width
      fit(18 + size)
      place(icon, 14)
      leading += 4
      place(label, size)
      leading += 10
    }
    let plus = added.intrinsicContentSize.width
    let minus = removed.intrinsicContentSize.width
    fit(plus + minus + 4)
    leading = max(leading, end - plus - minus - 4)
    place(added, plus)
    leading += 4
    place(removed, minus)
    return top + height + 6
  }
}
