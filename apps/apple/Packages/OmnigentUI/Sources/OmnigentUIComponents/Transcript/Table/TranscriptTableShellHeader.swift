#if os(macOS)
  import AppKit
  import SwiftUI

  /// A shell invocation, timed and selectable as one disclosure button.
  final class TranscriptTableShellHeader: NSView {
    let toggle = TranscriptMessageActionButton()
    let command = NSTextField(labelWithString: "")
    let elapsed = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private let status = NSImageView()
    private let chevron = NSImageView()
    private let suffix = NSTextField(labelWithString: "")
    private let added = NSTextField(labelWithString: "")
    private let removed = NSTextField(labelWithString: "")
    private let subtitle = NSTextField(labelWithString: "")
    private var stateLabel = ""

    var expanded = false {
      didSet {
        toggle.setAccessibilityValue(expanded ? "Expanded" : "Collapsed")
        chevron.image = symbol(expanded ? "chevron.down" : "chevron.right")
        needsLayout = true
      }
    }

    init() {
      super.init(frame: .zero)
      for field in [command, suffix, elapsed, added, removed, subtitle] {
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
      suffix.font = .systemFont(ofSize: caption)
      elapsed.font = .monospacedDigitSystemFont(ofSize: caption, weight: .regular)
      added.font = .monospacedDigitSystemFont(ofSize: caption, weight: .medium)
      removed.font = added.font
      chevron.contentTintColor = .tertiaryLabelColor
      toggle.title = ""
      toggle.isBordered = false
      addSubview(toggle)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    private func symbol(_ name: String) -> NSImage? {
      NSImage(systemSymbolName: name, accessibilityDescription: nil)
    }

    func show(
      _ entry: ToolEntry, diff: DiffSummary?, style: TranscriptTableTextStyle, expanded: Bool
    ) {
      guard let activity = entry.call?.activity else { return }
      let presentation = TranscriptShellPresentation(entry, diff: diff)
      show(
        presentation, style: style, expanded: expanded,
        identifier: "tool-toggle-\(entry.id)", tooltip: activity.title)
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
      subtitle.font = codeFont
      command.stringValue = title.body
      suffix.stringValue = title.lineCountLabel ?? ""
      subtitle.stringValue = presentation.subtitle
      added.stringValue = presentation.added
      removed.stringValue = presentation.failureCount ?? presentation.removed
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
      added.textColor = color(.diffAdded)
      removed.textColor = color(presentation.failureCount == nil ? .diffRemoved : Theme.failure)
      self.expanded = expanded
      toggle.hoverColor = style.palette?.hover
      toggle.toolTip = tooltip
      toggle.setAccessibilityIdentifier(identifier)
      toggle.setAccessibilityLabel(title.label)
    }

    func setDuration(_ duration: String?) {
      let text = duration ?? ""
      if elapsed.stringValue != text {
        elapsed.stringValue = text
        needsLayout = true
      }
      toggle.setAccessibilityHelp(
        (["Shows details", stateLabel, text, added.stringValue, removed.stringValue]).filter {
          !$0.isEmpty
        }.joined(separator: ", "))
    }

    private var lineHeight: CGFloat {
      ceil(
        max(
          command.intrinsicContentSize.height, elapsed.intrinsicContentSize.height,
          Theme.Control.icon))
    }

    private var showsSubtitle: Bool { expanded && !subtitle.stringValue.isEmpty }

    var idealHeight: CGFloat {
      lineHeight + 2 * Theme.Spacing.small
        + (showsSubtitle ? Theme.Spacing.tiny + ceil(subtitle.intrinsicContentSize.height) : 0)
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
      for label in [removed, added, elapsed] {
        label.isHidden = label.stringValue.isEmpty
        if !label.isHidden { trailing(label, width: ceil(label.intrinsicContentSize.width)) }
      }
      let available = max(0, right - leading)
      suffix.isHidden = suffix.stringValue.isEmpty
      let suffixWidth =
        suffix.isHidden ? 0 : min(available, ceil(suffix.intrinsicContentSize.width))
      let commandWidth = min(
        max(0, available - suffixWidth - (suffix.isHidden ? 0 : gap)),
        ceil(command.intrinsicContentSize.width))
      command.frame = CGRect(x: leading, y: top, width: commandWidth, height: height)
      suffix.frame = CGRect(x: command.frame.maxX + gap, y: top, width: suffixWidth, height: height)
      subtitle.isHidden = !showsSubtitle
      if showsSubtitle {
        subtitle.frame = CGRect(
          x: leading, y: top + height + Theme.Spacing.tiny, width: available,
          height: ceil(subtitle.intrinsicContentSize.height))
      }
    }
  }
#endif
