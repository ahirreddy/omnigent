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
    private static var symbols: [String: NSImage] = [:]
    private var rtl = false
    let toggle = TranscriptMessageActionButton()
    let command = NSTextField(labelWithString: "")
    let elapsed = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private let status = NSImageView()
    private let chevron = NSImageView()
    private var suffix: NSTextField?
    private var added: NSTextField?
    private var removed: NSTextField?
    private var subtitle: NSTextField?
    private var subtitleText = ""
    private var subtitleFont: NSFont = .systemFont(ofSize: 12)
    private var stateLabel = ""

    var expanded = false {
      didSet {
        subtitle = field(expanded ? subtitleText : "", reusing: subtitle, font: subtitleFont)
        toggle.setAccessibilityValue(expanded ? "Expanded" : "Collapsed")
        chevron.image = symbol(expanded ? "chevron.down" : (rtl ? "chevron.left" : "chevron.right"))
        needsLayout = true
      }
    }

    init() {
      super.init(frame: .zero)
      for field in [command, elapsed] {
        field.textColor = .secondaryLabelColor
        field.lineBreakMode = .byTruncatingTail
        field.maximumNumberOfLines = 1
        field.setAccessibilityElement(false)
        addSubview(field)
      }
      for image in [icon, status, chevron] {
        image.imageScaling = .scaleProportionallyDown
        image.setAccessibilityElement(false)
        addSubview(image)
      }
      let caption = NSFont.preferredFont(forTextStyle: .caption1).pointSize
      elapsed.font = .monospacedDigitSystemFont(ofSize: caption, weight: .regular)
      chevron.contentTintColor = .tertiaryLabelColor
      toggle.title = ""
      toggle.isBordered = false
      addSubview(toggle)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    private func symbol(_ name: String) -> NSImage? {
      if let image = Self.symbols[name] { return image }
      let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
      Self.symbols[name] = image
      return image
    }

    private func field(_ text: String, reusing existing: NSTextField?, font: NSFont) -> NSTextField?
    {
      guard !text.isEmpty else {
        existing?.stringValue = ""
        existing?.isHidden = true
        return existing
      }
      let field = existing ?? NSTextField(labelWithString: "")
      if existing == nil {
        field.lineBreakMode = .byTruncatingTail
        field.maximumNumberOfLines = 1
        field.setAccessibilityElement(false)
        field.textColor = .secondaryLabelColor
        addSubview(field, positioned: .below, relativeTo: toggle)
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
      func color(_ color: ThemeColor) -> NSColor {
        NSColor(Color(color.resolve(in: values).resolve(in: values)))
      }
      let state = presentation.status
      stateLabel = presentation.failureCount == nil ? String(localized: state.label) : ""
      icon.image = symbol(presentation.symbol)
      icon.contentTintColor = state == .failed ? color(Theme.failure) : .secondaryLabelColor
      status.isHidden = presentation.failureCount != nil
      status.image = symbol(state.symbol)
      status.contentTintColor =
        state == .failed
        ? color(Theme.failure) : (state == .completed ? .tertiaryLabelColor : .secondaryLabelColor)
      added?.textColor = color(.diffAdded)
      removed?.textColor = color(presentation.failureCount == nil ? .diffRemoved : Theme.failure)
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
      }
      if operand != nil || (title.file != nil && values.workspaceFileLinks != nil) {
        fileButton.show(
          title, links: values.workspaceFileLinks, font: command.font ?? .systemFont(ofSize: 12),
          changed: display)
      } else {
        display(nil)
      }
    }

    func setDuration(_ duration: String?) {
      let text = duration ?? ""
      if elapsed.stringValue != text {
        elapsed.stringValue = text
        needsLayout = true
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
          command.intrinsicContentSize.height, elapsed.intrinsicContentSize.height,
          Theme.Control.icon))
    }

    private var showsSubtitle: Bool { expanded && !subtitleText.isEmpty }

    var idealHeight: CGFloat {
      lineHeight + 2 * Theme.Spacing.small
        + (showsSubtitle
          ? Theme.Spacing.tiny + ceil(subtitle?.intrinsicContentSize.height ?? 0) : 0)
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
      func trailing(_ view: NSView, width: CGFloat) {
        let fitted = min(width, max(0, right - leading))
        view.frame = CGRect(x: right - fitted, y: top, width: fitted, height: height)
        right -= fitted + gap
      }
      trailing(chevron, width: 10)
      if !status.isHidden { trailing(status, width: 14) }
      elapsed.isHidden = elapsed.stringValue.isEmpty
      for label in [removed, added, elapsed].compactMap({ $0 }) where !label.isHidden {
        trailing(label, width: ceil(label.intrinsicContentSize.width))
      }
      let available = max(0, right - leading)
      let suffixWidth =
        suffix.flatMap { $0.isHidden ? nil : min(available, ceil($0.intrinsicContentSize.width)) }
        ?? 0
      let commandWidth = min(
        max(0, available - suffixWidth - (suffixWidth == 0 ? 0 : gap)),
        ceil(command.intrinsicContentSize.width))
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
          height: ceil(subtitle.intrinsicContentSize.height))
      }
      if rtl {
        for item in subviews where item !== toggle && !item.isHidden {
          item.frame.origin.x = bounds.width - item.frame.maxX
        }
      }
    }
  }
#endif
