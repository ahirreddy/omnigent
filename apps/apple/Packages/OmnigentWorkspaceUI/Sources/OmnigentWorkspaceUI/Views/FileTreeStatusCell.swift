#if os(macOS)
  import AppKit

  final class FileTreeStatusCell: NSTableCellView {
    private let label = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private let spinner = NSProgressIndicator()
    private let button = NSButton()
    private var labelWidth: CGFloat = 0
    private var buttonWidth: CGFloat = 0
    private var indentation: CGFloat = 8
    private var status: FileTreeStatus?
    private var directory = ""
    private weak var model: FileTreeModel?

    override init(frame frameRect: NSRect) {
      super.init(frame: frameRect)
      spinner.style = .spinning
      spinner.controlSize = .mini
      spinner.isDisplayedWhenStopped = false
      icon.contentTintColor = .systemOrange
      icon.setAccessibilityElement(false)
      label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
      label.textColor = .secondaryLabelColor
      label.lineBreakMode = .byTruncatingTail
      button.isBordered = false
      button.controlSize = .small
      button.contentTintColor = .controlAccentColor
      button.target = self
      button.action = #selector(activateStatus)
      for item in [spinner, icon, label, button] { addSubview(item) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ row: FileTreeModel.Row, model: FileTreeModel) {
      self.model = model
      directory = row.directory
      let inset = CGFloat(row.depth) * 14 + 8
      if indentation != inset {
        indentation = inset
        needsLayout = true
      }
      guard let next = FileTreeStatus(row.content), status != next else { return }
      status = next
      label.stringValue = next.text
      label.isHidden = next.text.isEmpty
      icon.image = next.symbol.flatMap {
        NSImage(systemSymbolName: $0, accessibilityDescription: nil)
      }
      icon.isHidden = next.symbol == nil
      spinner.isHidden = !next.loading
      if next.loading { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
      button.title = next.action?.title ?? ""
      button.isHidden = next.action == nil
      toolTip = next.text.isEmpty ? nil : next.text
      labelWidth = ceil(label.intrinsicContentSize.width)
      buttonWidth = ceil(button.intrinsicContentSize.width)
      needsLayout = true
    }

    override func layout() {
      super.layout()
      var leading = min(indentation, max(8, bounds.width - 55))
      func place(_ item: NSView, width: CGFloat, height: CGFloat) {
        guard !item.isHidden else { return }
        let origin =
          userInterfaceLayoutDirection == .rightToLeft ? bounds.width - leading - width : leading
        item.frame = CGRect(
          x: origin, y: floor((bounds.height - height) / 2), width: width, height: height)
        leading += width + 5
      }
      place(spinner, width: 12, height: 12)
      place(icon, width: 14, height: 14)
      let reserved = button.isHidden ? 0 : buttonWidth + 5
      place(
        label, width: min(labelWidth, max(0, bounds.width - leading - reserved - 5)), height: 18)
      place(button, width: buttonWidth, height: 20)
    }

    @objc private func activateStatus() {
      guard let action = status?.action, let model else { return }
      let path = directory
      Task { await action.perform(in: path, model: model) }
    }
  }
#endif
