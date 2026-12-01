#if os(macOS)
  import AppKit

  final class MacArchiveSessionCell: NSTableCellView {
    private let check = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let title = NSTextField(wrappingLabelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let restore = NSButton(title: "Unarchive", target: nil, action: nil)
    private let trash = NSButton()
    var didSelect: (() -> Void)?
    var didRestore: (() -> Void)?
    var didDelete: (() -> Void)?

    override init(frame: NSRect) {
      super.init(frame: frame)
      for view in [check, title, detail, restore, trash] { addSubview(view) }
      title.font = .systemFont(ofSize: NSFont.systemFontSize)
      detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
      detail.textColor = .secondaryLabelColor
      detail.lineBreakMode = .byTruncatingMiddle
      check.target = self
      check.action = #selector(selectRow)
      restore.target = self
      restore.action = #selector(restoreRow)
      restore.bezelStyle = .rounded
      restore.controlSize = .small
      trash.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
      trash.imagePosition = .imageOnly
      trash.target = self
      trash.action = #selector(deleteRow)
      trash.isBordered = false
    }

    required init?(coder: NSCoder) { nil }

    private static let margin: CGFloat = 12
    private static let gap: CGFloat = 6
    private static let checkWidth: CGFloat = 18
    private static let restoreWidth: CGFloat = 76
    private static let trashWidth: CGFloat = 24

    private static func textWidth(_ width: CGFloat, restore: Bool, delete: Bool) -> CGFloat {
      let controls = (restore ? restoreWidth + gap : 0) + (delete ? trashWidth + gap : 0)
      return max(1, width - 2 * margin - checkWidth - gap - controls)
    }

    static func height(for session: SessionSummary, width: CGFloat, restore: Bool, delete: Bool)
      -> CGFloat
    {
      let measure = textWidth(width, restore: restore, delete: delete)
      let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
      let title = session.title.boundingRect(
        with: NSSize(width: max(1, measure - 4), height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
      let detail: CGFloat = session.agentName.isEmpty && session.workspace.isEmpty ? 0 : 16
      return max(44, ceil(title.height) + detail + 12)
    }

    func apply(
      _ session: SessionSummary, selected: Bool, restore canRestore: Bool, delete canDelete: Bool,
      enabled: Bool
    ) {
      title.stringValue = session.title
      detail.stringValue = [session.agentName, session.workspace].filter { !$0.isEmpty }.joined(
        separator: " · ")
      detail.isHidden = detail.stringValue.isEmpty
      check.setAccessibilityLabel("Select \(session.title)")
      trash.setAccessibilityLabel("Delete \(session.title)")
      check.state = selected ? .on : .off
      restore.isHidden = !canRestore
      trash.isHidden = !canDelete
      for button in [check, restore, trash] { button.isEnabled = enabled }
      needsLayout = true
    }

    override func layout() {
      super.layout()
      let left = Self.margin + Self.checkWidth + Self.gap
      let width = Self.textWidth(bounds.width, restore: !restore.isHidden, delete: !trash.isHidden)
      let box = NSRect(x: left, y: 0, width: width, height: bounds.height)
      let titleHeight = min(bounds.height, ceil(title.cell?.cellSize(forBounds: box).height ?? 18))
      let detailHeight: CGFloat = detail.isHidden ? 0 : 16
      let bottom = floor((bounds.height - titleHeight - detailHeight) / 2)
      title.frame = NSRect(x: left, y: bottom + detailHeight, width: width, height: titleHeight)
      detail.frame = NSRect(x: left, y: bottom, width: width, height: detailHeight)
      check.frame = NSRect(
        x: Self.margin, y: floor(bounds.midY - 10), width: Self.checkWidth, height: 20)
      var buttonOrigin = left + width + Self.gap
      if !restore.isHidden {
        restore.frame = NSRect(
          x: buttonOrigin, y: floor(bounds.midY - 12), width: Self.restoreWidth, height: 24)
        buttonOrigin += Self.restoreWidth + Self.gap
      }
      trash.frame = NSRect(
        x: buttonOrigin, y: floor(bounds.midY - 12), width: Self.trashWidth, height: 24)
    }

    @objc private func selectRow() { didSelect?() }
    @objc private func restoreRow() { didRestore?() }
    @objc private func deleteRow() { didDelete?() }
  }
#endif
