#if os(macOS)
  import AppKit

  struct MacChoiceStyle: Equatable {
    let bodySize: CGFloat
    let captionSize: CGFloat
    let rtl: Bool
    let failure: NSColor

    func titleFont(for row: MacPullRequestChoiceRow) -> NSFont {
      if case .heading = row { return .systemFont(ofSize: captionSize, weight: .semibold) }
      return .systemFont(ofSize: bodySize)
    }

    func geometry(for row: MacPullRequestChoiceRow, width: CGFloat) -> Geometry {
      let margin: CGFloat = 7
      let hasCheck = row.item != nil
      let start = hasCheck ? margin + 22 : margin
      let available = max(1, width - start - margin)
      let title: String
      switch row {
      case .heading(let text), .notice(let text, _): title = text
      case .choice(let item, _): title = item.title
      }
      func height(_ text: String, font: NSFont) -> CGFloat {
        let bounds = text.boundingRect(
          with: NSSize(width: max(1, available - 4), height: .greatestFiniteMagnitude),
          options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
        return ceil(max(bounds.height, font.ascender - font.descender + font.leading)) + 1
      }
      let titleHeight = height(title, font: titleFont(for: row))
      let detailHeight =
        row.item?.detail.map { height($0, font: .systemFont(ofSize: captionSize)) } ?? 0
      let total = max(24, titleHeight + detailHeight + 6)
      let textTop = floor((total - titleHeight - detailHeight) / 2)
      let textLeft = rtl ? margin : start
      return Geometry(
        height: total,
        check: NSRect(
          x: rtl ? width - margin - 18 : margin, y: (total - 18) / 2, width: 18, height: 18),
        title: NSRect(x: textLeft, y: textTop, width: available, height: titleHeight),
        detail: NSRect(
          x: textLeft, y: textTop + titleHeight, width: available, height: detailHeight))
    }

    struct Geometry {
      let height: CGFloat
      let check, title, detail: NSRect
    }
  }

  final class MacPullRequestChoiceCell: NSTableCellView {
    let check = MacPressButton()
    private let title = NSTextField(wrappingLabelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private var row: MacPullRequestChoiceRow?
    private var style: MacChoiceStyle?
    private var checked = false
    var toggle: (() -> Void)?
    var itemID: String? { row?.item?.id }
    override var isFlipped: Bool { true }

    init() {
      super.init(frame: .zero)
      check.setButtonType(.switch)
      check.title = ""
      check.setAccessibilityElement(true)
      check.setAccessibilityRole(.checkBox)
      addSubview(check)
      addSubview(title)
      addSubview(detail)
      detail.textColor = .secondaryLabelColor
      for field in [title, detail] {
        field.setAccessibilityElement(false)
        field.maximumNumberOfLines = 0
      }
      check.target = self
      check.action = #selector(pressed)
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func apply(_ row: MacPullRequestChoiceRow, style: MacChoiceStyle, checked: Bool, enabled: Bool)
    {
      self.checked = checked
      check.state = checked ? .on : .off
      check.setAccessibilityValue(checked)
      check.isEnabled = enabled
      guard self.row != row || self.style != style else { return }
      check.cancelPress()
      self.row = row
      self.style = style
      title.font = style.titleFont(for: row)
      detail.font = .systemFont(ofSize: style.captionSize)
      title.alignment = style.rtl ? .right : .left
      detail.alignment = title.alignment
      detail.stringValue = row.item?.detail ?? ""
      detail.isHidden = row.item?.detail == nil
      check.isHidden = row.item == nil
      switch row {
      case .choice(let item, let typed):
        title.stringValue = item.title
        title.textColor = .labelColor
        let label = [item.title, item.detail].compactMap { $0 }.joined(separator: ", ")
        let identifier = typed ? "pr-reviewer-typed" : "pr-choice-\(item.id)"
        check.setAccessibilityLabel(label)
        check.cell?.setAccessibilityLabel(label)
        check.setAccessibilityIdentifier(identifier)
        check.cell?.setAccessibilityIdentifier(identifier)
        setAccessibilityElement(false)
        setAccessibilityChildren([check])
      case .heading(let text):
        showMessage(
          text, color: .secondaryLabelColor, role: NSAccessibility.Role(rawValue: "AXHeading"))
      case .notice(let text, let failed):
        showMessage(text, color: failed ? style.failure : .secondaryLabelColor, role: .staticText)
      }
      needsLayout = true
    }

    private func showMessage(_ text: String, color: NSColor, role: NSAccessibility.Role) {
      title.stringValue = text
      title.textColor = color
      setAccessibilityChildren([])
      setAccessibilityElement(true)
      setAccessibilityRole(role)
      setAccessibilityLabel(text)
    }

    @objc private func pressed() {
      // The provider owns the checked state, including when a request is declined.
      check.state = checked ? .on : .off
      toggle?()
    }

    override func layout() {
      super.layout()
      guard let row, let style else { return }
      let geometry = style.geometry(for: row, width: bounds.width)
      check.frame = geometry.check
      title.frame = geometry.title
      detail.frame = geometry.detail
    }
  }
#endif
