#if os(macOS)
  import AppKit
  import SwiftUI

  private final class PaletteResultButton: NSButton {
    override var acceptsFirstResponder: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
      super.hitTest(point) == nil ? nil : self
    }
  }

  final class MacPaletteResultCell: NSTableCellView {
    private let button = PaletteResultButton()
    private let icon = NSImageView()
    private let name = NSTextField(wrappingLabelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let breadcrumb = NSTextField(labelWithString: "")
    private let shortcut = NSTextField(labelWithString: "")
    private var entry: PaletteEntry?
    var activate: ((String) -> Void)?

    override init(frame: NSRect) {
      super.init(frame: frame)
      button.title = ""
      button.isBordered = false
      button.target = self
      button.action = #selector(pressed)
      button.translatesAutoresizingMaskIntoConstraints = false
      button.setAccessibilityElement(true)
      addSubview(button)
      wantsLayer = true
      let labels = NSStackView(views: [name, breadcrumb, detail])
      labels.orientation = .vertical
      labels.alignment = .leading
      labels.spacing = Theme.Spacing.tiny
      let line = NSStackView(views: [icon, labels, shortcut])
      line.distribution = .fill
      line.alignment = .centerY
      line.spacing = Theme.Spacing.medium
      line.translatesAutoresizingMaskIntoConstraints = false
      for view in [labels, line, icon, name, breadcrumb, detail, shortcut] {
        view.setAccessibilityElement(false)
      }
      name.maximumNumberOfLines = 0
      detail.maximumNumberOfLines = 2
      detail.lineBreakMode = .byTruncatingTail
      breadcrumb.lineBreakMode = .byTruncatingTail
      detail.textColor = .secondaryLabelColor
      breadcrumb.textColor = .secondaryLabelColor
      shortcut.textColor = .secondaryLabelColor
      icon.imageScaling = .scaleProportionallyDown
      shortcut.setContentHuggingPriority(.required, for: .horizontal)
      labels.setContentHuggingPriority(.defaultLow, for: .horizontal)
      for label in [name, detail, breadcrumb] {
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      }
      button.addSubview(line)
      NSLayoutConstraint.activate([
        button.leadingAnchor.constraint(equalTo: leadingAnchor),
        button.trailingAnchor.constraint(equalTo: trailingAnchor),
        button.topAnchor.constraint(equalTo: topAnchor),
        button.bottomAnchor.constraint(equalTo: bottomAnchor),
        icon.widthAnchor.constraint(equalToConstant: 24),
        line.leadingAnchor.constraint(
          equalTo: button.leadingAnchor, constant: Theme.Spacing.medium),
        line.trailingAnchor.constraint(
          equalTo: button.trailingAnchor, constant: -Theme.Spacing.medium),
        line.topAnchor.constraint(equalTo: button.topAnchor, constant: Theme.Spacing.small),
        line.bottomAnchor.constraint(equalTo: button.bottomAnchor, constant: -Theme.Spacing.small),
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(
      _ next: PaletteEntry, highlighted: (title: AttributedString, detail: AttributedString)
    ) {
      let labelFont = NSFont.preferredFont(forTextStyle: .callout)
      let caption = NSFont.preferredFont(forTextStyle: .caption1)
      if entry?.symbol != next.symbol {
        icon.image = NSImage(systemSymbolName: next.symbol, accessibilityDescription: nil)
      }
      name.attributedStringValue = PaletteEntry.styled(
        highlighted.title, size: labelFont.pointSize, weight: .medium)
      detail.attributedStringValue = PaletteEntry.styled(
        highlighted.detail, size: caption.pointSize, weight: .regular)
      detail.isHidden = next.detail.isEmpty
      if let crumb = next.breadcrumb {
        breadcrumb.attributedStringValue = crumb.attributedCaption(font: caption)
      }
      breadcrumb.isHidden = next.breadcrumb == nil
      shortcut.font = .monospacedSystemFont(ofSize: caption.pointSize, weight: .regular)
      shortcut.stringValue = next.shortcut
      shortcut.isHidden = next.shortcut.isEmpty
      button.isEnabled = next.isEnabled
      button.setAccessibilityIdentifier("palette-result-\(next.id)")
      button.setAccessibilityLabel(next.accessibilityLabel)
      alphaValue = next.isEnabled ? 1 : 0.45
      entry = next
    }

    func mark(_ selected: Bool, color: NSColor) {
      layer?.backgroundColor = selected ? color.cgColor : nil
      button.setAccessibilitySelected(selected)
    }

    @objc private func pressed() {
      if let entry, entry.isEnabled { activate?(entry.id) }
    }
  }
#endif
