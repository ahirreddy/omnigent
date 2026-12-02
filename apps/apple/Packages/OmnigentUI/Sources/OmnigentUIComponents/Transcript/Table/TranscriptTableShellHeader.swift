#if os(macOS)
  import AppKit
  import SwiftUI

  /// The timed tool disclosure and its independently actionable file operand.
  final class TranscriptTableShellHeader: NSView {
    private var operand: TranscriptToolFileButton?
    var fileIdentifier: String? {
      didSet { operand?.setAccessibilityIdentifier(fileIdentifier) }
    }
    var fileButton: TranscriptToolFileButton {
      if let operand { return operand }
      let button = TranscriptToolFileButton(frame: .zero)
      button.setAccessibilityIdentifier(fileIdentifier)
      button.menu = toggle.menu
      addSubview(button)
      operand = button
      return button
    }
    private var rtl = false
    let toggle = TranscriptMessageActionButton()
    let command = TranscriptToolHeaderLabel(textCell: "")
    let elapsed = TranscriptToolHeaderLabel(textCell: "")
    private let icon = TranscriptToolHeaderSymbol(imageCell: nil)
    private let status = TranscriptToolHeaderSymbol(imageCell: nil)
    private let chevron = TranscriptToolHeaderSymbol(imageCell: nil)
    private var suffix: TranscriptToolHeaderLabel?
    private var added: TranscriptToolHeaderLabel?
    private var removed: TranscriptToolHeaderLabel?
    private var subtitle: TranscriptToolHeaderLabel?
    private var subtitleText = ""
    private var subtitleFont: NSFont = .systemFont(ofSize: 12)
    private var stateLabel = ""

    var expanded = false {
      didSet {
        subtitle = field(expanded ? subtitleText : "", reusing: subtitle, font: subtitleFont)
        toggle.setAccessibilityValue(expanded ? "Expanded" : "Collapsed")
        chevron.show(
          expanded ? "chevron.down" : (rtl ? "chevron.left" : "chevron.right"),
          tint: .tertiaryLabelColor)
        needsDisplay = true
        needsLayout = true
      }
    }

    init() {
      super.init(frame: .zero)
      for field in [command, elapsed] {
        field.textColor = .secondaryLabelColor
        field.lineBreakMode = .byTruncatingTail
        field.usesSingleLineMode = true
      }
      let caption = NSFont.preferredFont(forTextStyle: .caption1).pointSize
      elapsed.font = .monospacedDigitSystemFont(ofSize: caption, weight: .regular)
      toggle.title = ""
      toggle.isBordered = false
      addSubview(toggle)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    private func field(_ text: String, reusing existing: TranscriptToolHeaderLabel?, font: NSFont)
      -> TranscriptToolHeaderLabel?
    {
      guard !text.isEmpty else {
        existing?.stringValue = ""
        existing?.isHidden = true
        return existing
      }
      let field = existing ?? TranscriptToolHeaderLabel(textCell: "")
      if existing == nil {
        field.lineBreakMode = .byTruncatingTail
        field.usesSingleLineMode = true
        field.textColor = .secondaryLabelColor
      }
      field.isHidden = false
      field.stringValue = text
      field.font = font
      return field
    }

    func show(
      _ presentation: TranscriptShellPresentation, style: TranscriptTableTextStyle,
      expanded: Bool, identifier: String, tooltip: String?
    ) {
      let title = presentation.title
      let code = style.style?.code ?? MessageCodeFont()
      let codeFont = code.font(size: 12, weight: code.isHeavier ? .medium : .regular)
      command.font =
        title.body.hasPrefix("$ ")
        ? codeFont
        : .systemFont(
          ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize, weight: .medium)
      subtitleFont = codeFont
      subtitleText = presentation.subtitle
      let caption = NSFont.preferredFont(forTextStyle: .caption1).pointSize
      let digits = NSFont.monospacedDigitSystemFont(ofSize: caption, weight: .medium)
      suffix = field(
        title.lineCountLabel ?? "", reusing: suffix, font: .systemFont(ofSize: caption))
      added = field(presentation.added, reusing: added, font: digits)
      removed = field(
        presentation.failureCount ?? presentation.removed, reusing: removed, font: digits)
      let values = style.environment.values ?? EnvironmentValues()
      showStatus(presentation, values: values)
      rtl = values.layoutDirection == .rightToLeft
      self.expanded = expanded
      toggle.hoverColor = style.palette?.hover
      toggle.toolTip = tooltip
      toggle.setAccessibilityIdentifier(identifier)
      let display: (ToolFileAction?) -> Void = { [weak self] file in
        guard let self else { return }
        command.stringValue = file?.verb ?? title.body
        toggle.setAccessibilityLabel(file.map { "\($0.verb) \($0.path)" } ?? title.label)
        needsLayout = true
        needsDisplay = true
      }
      if operand != nil || (title.file != nil && values.workspaceFileLinks != nil) {
        fileButton.show(
          title, links: values.workspaceFileLinks, font: command.font ?? .systemFont(ofSize: 12),
          changed: display)
      } else {
        display(nil)
      }
    }

    private func showStatus(_ presentation: TranscriptShellPresentation, values: EnvironmentValues)
    {
      func color(_ color: ThemeColor) -> NSColor {
        NSColor(Color(color.resolve(in: values).resolve(in: values)))
      }
      let state = presentation.status
      stateLabel = presentation.failureCount == nil ? String(localized: state.label) : ""
      icon.show(
        presentation.symbol, tint: state == .failed ? color(Theme.failure) : .secondaryLabelColor)
      status.isHidden = presentation.failureCount != nil
      status.show(
        state.symbol,
        tint: state == .failed
          ? color(Theme.failure)
          : (state == .completed ? .tertiaryLabelColor : .secondaryLabelColor))
      added?.textColor = color(.diffAdded)
      removed?.textColor = color(presentation.failureCount == nil ? .diffRemoved : Theme.failure)
    }

    func setDuration(_ duration: String?) {
      let text = duration ?? ""
      if elapsed.stringValue != text {
        elapsed.stringValue = text
        needsLayout = true
        needsDisplay = true
      }
      toggle.setAccessibilityHelp(
        (["Shows details", stateLabel, text, added?.stringValue ?? "", removed?.stringValue ?? ""])
          .filter {
            !$0.isEmpty
          }.joined(separator: ", "))
    }

    private var lineHeight: CGFloat {
      ceil(
        max(
          command.cellSize.height, elapsed.cellSize.height,
          Theme.Control.icon))
    }

    private var showsSubtitle: Bool { expanded && !subtitleText.isEmpty }

    var idealHeight: CGFloat {
      lineHeight + 2 * Theme.Spacing.small
        + (showsSubtitle
          ? Theme.Spacing.tiny + ceil(subtitle?.cellSize.height ?? 0) : 0)
    }

    override func layout() {
      super.layout()
      toggle.frame = bounds
      let gap = Theme.Spacing.small
      let top = gap
      let height = lineHeight
      let iconWidth = Theme.Control.icon
      let leading = iconWidth + 2 * gap
      icon.frame = CGRect(x: gap, y: top, width: iconWidth, height: height)
      var right = max(leading, bounds.width - gap)
      func trailing(width: CGFloat) -> CGRect {
        let fitted = min(width, max(0, right - leading))
        let frame = CGRect(x: right - fitted, y: top, width: fitted, height: height)
        right -= fitted + gap
        return frame
      }
      chevron.frame = trailing(width: 10)
      if !status.isHidden { status.frame = trailing(width: 14) }
      elapsed.isHidden = elapsed.stringValue.isEmpty
      for label in [removed, added, elapsed].compactMap({ $0 }) where !label.isHidden {
        label.frame = trailing(width: ceil(label.cellSize.width))
      }
      let available = max(0, right - leading)
      let suffixWidth =
        suffix.flatMap { $0.isHidden ? nil : min(available, ceil($0.cellSize.width)) }
        ?? 0
      let commandWidth = min(
        max(0, available - suffixWidth - (suffixWidth == 0 ? 0 : gap)),
        ceil(command.cellSize.width))
      command.frame = CGRect(x: leading, y: top, width: commandWidth, height: height)
      suffix?.frame = CGRect(
        x: command.frame.maxX + gap, y: top, width: suffixWidth, height: height)
      if let fileButton = operand, !fileButton.isHidden {
        let start = command.frame.maxX + gap
        let fileWidth = min(max(0, right - start), ceil(fileButton.intrinsicContentSize.width))
        fileButton.frame = CGRect(x: start, y: top, width: fileWidth, height: height)
      }
      if showsSubtitle, let subtitle {
        subtitle.frame = CGRect(
          x: leading, y: top + height + Theme.Spacing.tiny, width: available,
          height: ceil(subtitle.cellSize.height))
      }
      if rtl { mirrorFrames() }
      needsDisplay = true
    }

    private func mirrorFrames() {
      for field in labels where !field.isHidden {
        field.frame.origin.x = bounds.width - field.frame.maxX
      }
      for item in [icon, status, chevron] { item.frame.origin.x = bounds.width - item.frame.maxX }
      if let operand, !operand.isHidden {
        operand.frame.origin.x = bounds.width - operand.frame.maxX
      }
    }

    private var labels: [TranscriptToolHeaderLabel] {
      [command, elapsed, suffix, added, removed, subtitle].compactMap { $0 }
    }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      for field in labels where !field.isHidden && dirtyRect.intersects(field.frame) {
        field.paint(in: self)
      }
      for item in [icon, status, chevron] where !item.isHidden && dirtyRect.intersects(item.frame) {
        item.draw(withFrame: item.frame, in: self)
      }
    }
  }
#endif
