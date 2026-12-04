#if os(macOS)
  import AppKit

  final class MacPaletteStatusCell: NSTableCellView {
    private let progress = NSProgressIndicator()
    private let warning = NSImageView()
    private let message = NSTextField(wrappingLabelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let button = NSButton()
    private let labels = NSStackView()
    private var trailing: NSLayoutConstraint?
    private var content: PaletteSearchStatus.Content?
    private var action: (() -> Void)?

    override init(frame frameRect: NSRect) {
      super.init(frame: frameRect)
      progress.style = .spinning
      progress.controlSize = .small
      progress.setAccessibilityElement(false)
      warning.image = NSImage(
        systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
      warning.contentTintColor = .secondaryLabelColor
      warning.setAccessibilityElement(false)
      message.font = .preferredFont(forTextStyle: .callout)
      detail.font = .preferredFont(forTextStyle: .caption1)
      detail.maximumNumberOfLines = 2
      detail.lineBreakMode = .byTruncatingTail
      labels.orientation = .vertical
      labels.alignment = .leading
      labels.spacing = Theme.Spacing.tiny
      for field in [message, detail] {
        field.textColor = .secondaryLabelColor
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        labels.addArrangedSubview(field)
      }
      labels.setContentHuggingPriority(.defaultLow, for: .horizontal)
      button.target = self
      button.action = #selector(activate)
      button.bezelStyle = .push
      button.setContentHuggingPriority(.required, for: .horizontal)
      let line = NSStackView(views: [progress, warning, labels, button])
      line.spacing = Theme.Spacing.small
      line.alignment = .centerY
      line.translatesAutoresizingMaskIntoConstraints = false
      addSubview(line)
      trailing = line.trailingAnchor.constraint(
        equalTo: trailingAnchor, constant: -Theme.Spacing.medium)
      NSLayoutConstraint.activate([
        line.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Theme.Spacing.medium),
        line.trailingAnchor.constraint(
          lessThanOrEqualTo: trailingAnchor, constant: -Theme.Spacing.medium),
        line.topAnchor.constraint(equalTo: topAnchor, constant: Theme.Spacing.small),
        line.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Theme.Spacing.small),
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ status: PaletteSearchStatus) {
      action = status.action
      let next = status.content
      guard content != next else { return }
      content = next
      progress.isHidden = next != .searching
      message.setAccessibilityIdentifier(next == .searching ? "palette-searching" : "")
      message.stringValue = next.message ?? ""
      labels.isHidden = next.message == nil
      warning.isHidden = next.failure == nil
      detail.isHidden = next.failure == nil
      detail.stringValue = next.failure ?? ""
      trailing?.isActive = next.failure != nil
      button.isHidden = next.button == nil
      button.isBordered = next.failure != nil
      button.title = next.button?.title ?? ""
      button.setAccessibilityIdentifier(next.button?.identifier ?? "")
      updateProgress()
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      updateProgress()
    }

    private func updateProgress() {
      if content == .searching, unsafe window != nil {
        progress.startAnimation(nil)
      } else {
        progress.stopAnimation(nil)
      }
    }

    @objc private func activate() { action?() }
  }
#endif
