#if os(macOS)
  import AppKit
  import SwiftUI

  final class MacSubagentRow: NSTableCellView {
    let button = MacPressButton()
    private let icon = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let subtitle = NSTextField(labelWithString: "")
    private let status = NSTextField(labelWithString: "")
    private let mark = NSView()
    private let progress = NSProgressIndicator()
    private var childID = ""
    private var rtl = false
    private var animates = false
    var choose: ((String) -> Void)?
    override var isFlipped: Bool { true }

    static func height(for child: SubagentChild) -> CGFloat {
      child.composerSubtitle == nil ? 31 : 46
    }

    init() {
      super.init(frame: .zero)
      icon.image = NSImage(systemSymbolName: SubagentRows.symbol, accessibilityDescription: nil)
      icon.contentTintColor = .secondaryLabelColor
      icon.imageScaling = .scaleProportionallyDown
      name.font = .preferredFont(forTextStyle: .callout)
      subtitle.font = .monospacedSystemFont(
        ofSize: NSFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .regular)
      subtitle.textColor = .secondaryLabelColor
      status.font = .preferredFont(forTextStyle: .caption1)
      for field in [name, subtitle, status] {
        field.maximumNumberOfLines = 1
        field.lineBreakMode = .byTruncatingTail
      }
      progress.style = .spinning
      progress.controlSize = .mini
      progress.isDisplayedWhenStopped = true
      mark.wantsLayer = true
      mark.layer?.cornerRadius = 3
      for view in [icon, name, subtitle, status, mark, progress] {
        view.setAccessibilityElement(false)
        addSubview(view)
      }
      button.isBordered = false
      button.title = ""
      button.target = self
      button.action = #selector(activate)
      addSubview(button)
      setAccessibilityElement(false)
      setAccessibilityChildren([button])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ child: SubagentChild, environment: EnvironmentValues, enabled: Bool) {
      if childID != child.id { button.cancelPress() }
      childID = child.id
      name.stringValue = child.name
      subtitle.stringValue = child.composerSubtitle ?? ""
      subtitle.isHidden = child.composerSubtitle == nil
      status.stringValue = child.statusLabel
      let tint = NSColor(child.composerStatusTint.resolve(in: environment))
      status.textColor = tint
      mark.layer?.backgroundColor = tint.cgColor
      rtl = environment.layoutDirection == .rightToLeft
      name.alignment = rtl ? .right : .left
      subtitle.alignment = name.alignment
      status.alignment = rtl ? .left : .right
      progress.isHidden = !child.composerShowsProgress
      mark.isHidden = child.composerShowsProgress
      updateAnimation(child.composerShowsProgress && !environment.accessibilityReduceMotion)
      button.isEnabled = enabled
      button.toolTip = child.name
      button.setAccessibilityLabel(child.composerAccessibilityLabel)
      button.setAccessibilityHelp(enabled ? "Opens the sub-agent" : nil)
      button.setAccessibilityIdentifier(child.composerAccessibilityID)
      alphaValue = enabled ? 1 : 0.5
      needsLayout = true
    }

    private func updateAnimation(_ next: Bool) {
      guard animates != next else { return }
      animates = next
      if next { progress.startAnimation(nil) } else { progress.stopAnimation(nil) }
    }

    override func prepareForReuse() {
      super.prepareForReuse()
      button.cancelPress()
      updateAnimation(false)
    }

    @objc private func activate() { choose?(childID) }

    override func layout() {
      super.layout()
      let inset = Theme.Spacing.small + Theme.Spacing.extraSmall
      let textStart = inset + 20 + Theme.Spacing.small
      let trailing = max(textStart, bounds.width - inset)
      let statusWidth = min(
        ceil(status.intrinsicContentSize.width), max(0, trailing - textStart - 20))
      let statusStart = trailing - statusWidth
      let markWidth: CGFloat = progress.isHidden ? 6 : 12
      let markStart = statusStart - Theme.Spacing.extraSmall - markWidth
      func rect(_ leading: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat) -> NSRect {
        NSRect(
          x: rtl ? bounds.width - leading - width : leading, y: top, width: width, height: height)
      }
      icon.frame = rect(inset, 8, 20, 15)
      name.frame = rect(textStart, 8, max(0, markStart - Theme.Spacing.small - textStart), 16)
      subtitle.frame = rect(textStart, 25, max(0, trailing - textStart), 13)
      status.frame = rect(statusStart, 9, statusWidth, 14)
      let symbolFrame = rect(markStart, 8 + (15 - markWidth) / 2, markWidth, markWidth)
      mark.frame = symbolFrame
      progress.frame = symbolFrame
      button.frame = bounds.insetBy(dx: Theme.Spacing.small, dy: 0)
    }
  }
#endif
