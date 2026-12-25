import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit

  final class MacArchiveSessionCell: NSTableCellView {
    private static let margin: CGFloat = 12
    private static let gap: CGFloat = 6
    private static let checkWidth: CGFloat = 18
    private static let restoreWidth: CGFloat = 76
    private static let trashWidth: CGFloat = 24
    private let check = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let title = NativeLabel("", font: .systemFont(ofSize: NSFont.systemFontSize))
    private let detail = NativeLabel(
      "", font: .systemFont(ofSize: NSFont.smallSystemFontSize), secondary: true, lines: 1)
    private let restore = NativeButton("Unarchive")
    private let trash = NativeButton("Delete", symbol: "trash", role: .destructive, iconOnly: true)
    var didSelect: (() -> Void)?
    var didRestore: (() -> Void)?
    var didDelete: (() -> Void)?

    override init(frame: NSRect) {
      super.init(frame: frame)
      for view in [check, title, detail, restore, trash] { addSubview(view) }
      detail.lineBreakMode = .byTruncatingMiddle
      (check.target, check.action) = (self, #selector(selectRow))
      restore.setSmallControlSize()
      restore.onPress = { [weak self] in self?.didRestore?() }
      trash.onPress = { [weak self] in self?.didDelete?() }
    }
    required init?(coder: NSCoder) { nil }

    private static func textWidth(_ width: CGFloat, restore: Bool, delete: Bool) -> CGFloat {
      let controls = (restore ? restoreWidth + gap : 0) + (delete ? trashWidth + gap : 0)
      return max(1, width - 2 * margin - checkWidth - gap - controls)
    }

    static func height(for session: SessionSummary, width: CGFloat, restore: Bool, delete: Bool)
      -> CGFloat
    {
      let measure = textWidth(width, restore: restore, delete: delete)
      let rect = session.title.boundingRect(
        with: NSSize(width: max(1, measure - 4), height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading],
        attributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize)])
      let detail: CGFloat = session.agentName.isEmpty && session.workspace.isEmpty ? 0 : 16
      return max(44, ceil(rect.height) + detail + 12)
    }

    func apply(
      _ session: SessionSummary, selected: Bool, restore canRestore: Bool, delete canDelete: Bool,
      enabled: Bool
    ) {
      title.value = session.title
      detail.value = [session.agentName, session.workspace].filter { !$0.isEmpty }.joined(
        separator: " · ")
      detail.isHidden = detail.value.isEmpty
      check.configureAccessibility(label: "Select \(session.title)")
      trash.configureAccessibility(label: "Delete \(session.title)")
      check.state = selected ? .on : .off
      (restore.isHidden, trash.isHidden) = (!canRestore, !canDelete)
      for button in [check, restore, trash] { button.isEnabled = enabled }
      requestLayout()
    }

    override func layout() {
      super.layout()
      let left = Self.margin + Self.checkWidth + Self.gap
      let width = Self.textWidth(bounds.width, restore: !restore.isHidden, delete: !trash.isHidden)
      let titleHeight = min(bounds.height, max(18, title.height(for: width)))
      let detailHeight: CGFloat = detail.isHidden ? 0 : 16
      let bottom = floor((bounds.height - titleHeight - detailHeight) / 2)
      title.place(x: left, y: bottom + detailHeight, width: width, height: titleHeight)
      detail.place(x: left, y: bottom, width: width, height: detailHeight)
      check.place(x: Self.margin, y: floor(bounds.midY - 10), width: Self.checkWidth, height: 20)
      var origin = left + width + Self.gap
      if !restore.isHidden {
        restore.place(x: origin, y: floor(bounds.midY - 12), width: Self.restoreWidth, height: 24)
        origin += Self.restoreWidth + Self.gap
      }
      trash.place(x: origin, y: floor(bounds.midY - 12), width: Self.trashWidth, height: 24)
    }
    @objc private func selectRow() { didSelect?() }
  }
#else
  import UIKit

  private func pinToMargins(_ view: UIView, in contentView: UIView) {
    view.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(view)
    let guide = contentView.layoutMarginsGuide
    NSLayoutConstraint.activate([
      view.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
      view.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
      view.topAnchor.constraint(equalTo: guide.topAnchor),
      view.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
    ])
  }

  final class TouchArchivedHeaderCell: UITableViewCell {
    private let slot = NativeSlot(frame: .zero)
    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      selectionStyle = .none
      configureAccessibility(isElement: false)
      configureSemanticGroup()
      pinToMargins(slot, in: contentView)
    }
    required init?(coder: NSCoder) { nil }
    func show(_ view: NativeView, rtl: Bool) {
      contentView.semanticContentAttribute = rtl ? .forceRightToLeft : .forceLeftToRight
      slot.content = view
    }
  }

  final class TouchArchivedSessionCell: UITableViewCell {
    struct Actions {
      let select: () -> Void
      let unarchive: (() -> Void)?
      let delete: (() -> Void)?
    }
    private let check = UIButton(type: .system)
    private let titleLabel = NativeLabel("", font: .preferredFont(forTextStyle: .body))
    private let details = NativeLabel(
      "", font: .preferredFont(forTextStyle: .caption1), secondary: true, lines: 1)
    private let restore = NativeButton("Unarchive", symbol: "tray.and.arrow.up", iconOnly: true)
    private let trash = NativeButton("Delete", symbol: "trash", role: .destructive, iconOnly: true)
    private var actions: Actions?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      selectionStyle = .none
      details.lineBreakMode = .byTruncatingMiddle
      let labels = UIStackView(arrangedSubviews: [titleLabel, details])
      (labels.axis, labels.spacing) = (.vertical, 2)
      let line = UIStackView(arrangedSubviews: [check, labels, restore, trash])
      (line.alignment, line.spacing) = (.center, 4)
      pinToMargins(line, in: contentView)
      for button in [check, restore, trash] {
        let touchWidth = button.widthAnchor.constraint(equalToConstant: 44)
        touchWidth.priority = UILayoutPriority(999)
        touchWidth.isActive = true
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
      }
      check.addAction(UIAction { [weak self] _ in self?.actions?.select() }, for: .touchUpInside)
      restore.onPress = { [weak self] in self?.actions?.unarchive?() }
      trash.onPress = { [weak self] in self?.actions?.delete?() }
    }
    required init?(coder: NSCoder) { nil }

    func show(_ session: SessionSummary, selected: Bool, enabled: Bool, actions: Actions) {
      titleLabel.value = session.title
      details.value = [session.agentName, session.workspace].filter { !$0.isEmpty }.joined(
        separator: " · ")
      details.isHidden = details.value.isEmpty
      check.setButtonImage(UIImage(systemName: selected ? "checkmark.circle.fill" : "circle"))
      check.configureAccessibility(
        label: "Select \(session.title)", role: .button, selected: selected)
      restore.configureAccessibility(label: "Unarchive \(session.title)")
      trash.configureAccessibility(label: "Delete \(session.title)")
      (restore.isHidden, trash.isHidden) = (actions.unarchive == nil, actions.delete == nil)
      for button in [check, restore, trash] { button.isEnabled = enabled }
      self.actions = actions
    }
  }
#endif
