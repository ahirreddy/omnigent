#if os(macOS)
  import AppKit

  final class MacPolicyCell: NSTableCellView {
    private static let margin: CGFloat = 12
    private static let gap: CGFloat = 8
    private static let switchWidth: CGFloat = 42
    private static let deleteWidth: CGFloat = 24
    private let name = NSTextField(wrappingLabelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let toggle = NSSwitch()
    private let trash = NSButton()
    private var isOn = false
    var setEnabled: ((Bool) -> Void)?
    var remove: (() -> Void)?

    override init(frame: NSRect) {
      super.init(frame: frame)
      name.font = .systemFont(ofSize: NSFont.systemFontSize)
      detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
      detail.textColor = .secondaryLabelColor
      toggle.target = self
      toggle.action = #selector(toggleValue)
      trash.isBordered = false
      trash.imagePosition = .imageOnly
      trash.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
      trash.target = self
      trash.action = #selector(requestDelete)
      for view in [name, detail, toggle, trash] { addSubview(view) }
    }

    required init?(coder: NSCoder) { nil }

    private static func textWidth(_ width: CGFloat, showsDelete: Bool) -> CGFloat {
      max(1, width - 2 * margin - switchWidth - gap - (showsDelete ? deleteWidth + gap : 0))
    }

    private static func labelHeight(_ text: String, width: CGFloat, fontSize: CGFloat) -> CGFloat {
      guard !text.isEmpty else { return 0 }
      let measure = NSSize(width: max(1, width - 4), height: .greatestFiniteMagnitude)
      return ceil(
        text.boundingRect(
          with: measure, options: [.usesLineFragmentOrigin, .usesFontLeading],
          attributes: [.font: NSFont.systemFont(ofSize: fontSize)]
        ).height)
    }

    static func height(_ row: ServerSettingRow, width: CGFloat, showsDelete: Bool) -> CGFloat {
      let width = textWidth(width, showsDelete: showsDelete)
      let name = labelHeight(row.name, width: width, fontSize: NSFont.systemFontSize)
      let detail = labelHeight(row.policyDetail, width: width, fontSize: NSFont.smallSystemFontSize)
      return max(44, name + detail + 12)
    }

    func apply(
      _ row: ServerSettingRow, allowsToggle: Bool, showsDelete: Bool, enabled: Bool,
      rightToLeft: Bool
    ) {
      let direction: NSUserInterfaceLayoutDirection = rightToLeft ? .rightToLeft : .leftToRight
      let hidesDelete = !showsDelete
      if name.stringValue != row.name || detail.stringValue != row.policyDetail
        || trash.isHidden != hidesDelete || userInterfaceLayoutDirection != direction
      {
        name.stringValue = row.name
        detail.stringValue = row.policyDetail
        userInterfaceLayoutDirection = direction
        name.alignment = rightToLeft ? .right : .left
        detail.alignment = name.alignment
        toggle.userInterfaceLayoutDirection = direction
        trash.isHidden = hidesDelete
        toggle.setAccessibilityLabel(row.name)
        toggle.setAccessibilityHelp(row.policyDetail)
        trash.setAccessibilityLabel("Delete \(row.name)")
        needsLayout = true
      }
      isOn = row.isEnabled
      let state: NSControl.StateValue = isOn ? .on : .off
      if toggle.state != state { toggle.state = state }
      let editable = allowsToggle && !row.isReadOnly
      if toggle.isEnabled != editable { toggle.isEnabled = editable }
      if trash.isEnabled != enabled { trash.isEnabled = enabled }
    }

    override func layout() {
      super.layout()
      let width = Self.textWidth(bounds.width, showsDelete: !trash.isHidden)
      let nameHeight = Self.labelHeight(
        name.stringValue, width: width, fontSize: NSFont.systemFontSize)
      let detailHeight = Self.labelHeight(
        detail.stringValue, width: width, fontSize: NSFont.smallSystemFontSize)
      let bottom = floor((bounds.height - nameHeight - detailHeight) / 2)
      func frame(_ leading: CGFloat, _ bottom: CGFloat, _ width: CGFloat, _ height: CGFloat)
        -> CGRect
      {
        let left =
          userInterfaceLayoutDirection == .rightToLeft ? bounds.width - leading - width : leading
        return CGRect(x: left, y: bottom, width: width, height: height)
      }
      name.frame = frame(Self.margin, bottom + detailHeight, width, nameHeight)
      detail.frame = frame(Self.margin, bottom, width, detailHeight)
      let control = Self.margin + width + Self.gap
      toggle.frame = frame(control, floor(bounds.midY - 12), Self.switchWidth, 24)
      trash.frame = frame(
        control + Self.switchWidth + Self.gap, floor(bounds.midY - 12), Self.deleteWidth, 24)
    }

    @objc private func toggleValue() {
      let requested = toggle.state == .on
      toggle.state = isOn ? .on : .off
      setEnabled?(requested)
    }
    @objc private func requestDelete() { remove?() }
  }
#endif
