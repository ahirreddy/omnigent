#if os(macOS)
  import AppKit
  import SwiftUI

  /// One reusable file or folder. The outline supplies indentation and the native disclosure button.
  final class PullRequestOutlineCell: NSTableCellView {
    private let mark = NSImageView()
    private let glyph = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let added = NSTextField(labelWithString: "")
    private let removed = NSTextField(labelWithString: "")
    private let button = NSButton()
    private var highlighted = false
    var press: (() -> Void)?

    init() {
      super.init(frame: .zero)
      updateStatColors()
      mark.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)
      mark.contentTintColor = .secondaryLabelColor
      let statsFont = NSFont.monospacedDigitSystemFont(
        ofSize: NSFont.smallSystemFontSize, weight: .regular)
      added.font = statsFont
      removed.font = statsFont
      for label in [name, added, removed] {
        label.maximumNumberOfLines = 1
        label.setAccessibilityElement(false)
      }
      name.setContentHuggingPriority(.defaultLow, for: .horizontal)
      name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      mark.setAccessibilityElement(false)
      glyph.setAccessibilityElement(false)
      let stack = NSStackView(views: [mark, glyph, name, added, removed])
      stack.orientation = .horizontal
      stack.alignment = .centerY
      stack.spacing = Theme.Spacing.extraSmall
      stack.translatesAutoresizingMaskIntoConstraints = false
      addSubview(stack)
      button.title = ""
      button.isBordered = false
      button.target = self
      button.action = #selector(activate)
      button.translatesAutoresizingMaskIntoConstraints = false
      addSubview(button)
      NSLayoutConstraint.activate([
        mark.widthAnchor.constraint(equalToConstant: 12),
        glyph.widthAnchor.constraint(equalToConstant: 14),
        stack.leadingAnchor.constraint(equalTo: leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Theme.Spacing.small),
        stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        button.leadingAnchor.constraint(equalTo: leadingAnchor),
        button.trailingAnchor.constraint(equalTo: trailingAnchor),
        button.topAnchor.constraint(equalTo: topAnchor),
        button.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      updateStatColors()
    }

    private func updateStatColors() {
      let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      added.textColor = NSColor(dark ? StatusColors.diffAdded.dark : StatusColors.diffAdded.light)
      removed.textColor = NSColor(
        dark ? StatusColors.diffRemoved.dark : StatusColors.diffRemoved.light)
    }

    func show(_ node: PullRequestFileTree, active: String?, viewed: Set<String>, expanded: Bool) {
      let path: String
      switch node {
      case .folder(let title, let folderPath, _):
        path = folderPath
        mark.isHidden = true
        glyph.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        glyph.contentTintColor = .secondaryLabelColor
        name.stringValue = title
        name.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        name.textColor = .labelColor
        name.lineBreakMode = .byTruncatingHead
        added.isHidden = true
        removed.isHidden = true
        highlighted = false
        button.setAccessibilityIdentifier("pr-tree-folder-\(path)")
        button.setAccessibilityLabel(title)
        button.setAccessibilityValue(expanded ? "Expanded" : "Collapsed")
      case .file(let title, let file):
        path = file.path
        let isViewed = viewed.contains(path)
        mark.isHidden = false
        mark.alphaValue = isViewed ? 1 : 0
        glyph.image = NSImage(
          systemSymbolName: PullRequestFileGlyph.symbol(file.kind), accessibilityDescription: nil)
        glyph.contentTintColor = NSColor(PullRequestFileGlyph.color(file.kind))
        name.stringValue = title
        name.font = .systemFont(ofSize: NSFont.systemFontSize)
        name.textColor = isViewed ? .secondaryLabelColor : .labelColor
        name.lineBreakMode = .byTruncatingMiddle
        added.stringValue = file.added.map { "+\($0)" } ?? ""
        removed.stringValue = file.removed.map { "−\($0)" } ?? ""
        added.isHidden = file.added == nil
        removed.isHidden = file.removed == nil
        highlighted = active == path
        button.setAccessibilityIdentifier("pr-tree-file-\(path)")
        button.setAccessibilityLabel(isViewed ? "Viewed, \(path)" : path)
        button.setAccessibilityValue(
          [added.stringValue, removed.stringValue].filter { !$0.isEmpty }.joined(separator: " "))
      }
      button.toolTip = path
      button.setAccessibilitySelected(highlighted)
      needsDisplay = true
    }

    @objc private func activate() { press?() }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      if highlighted {
        NSColor.quaternaryLabelColor.setFill()
        NSBezierPath(
          roundedRect: bounds, xRadius: Theme.Radius.small / 2, yRadius: Theme.Radius.small / 2
        ).fill()
      }
    }
  }
#endif
