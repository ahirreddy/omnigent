#if os(macOS)
  import AppKit

  /// A read-only badge, clipboard request or dismissible error above the terminal.
  final class MacTerminalNotice: NSVisualEffectView {
    enum Kind: Equatable {
      case readOnly
      case clipboard(PendingClipboardWrite)
      case error(String)
    }

    let kind: Kind
    private weak var controller: TerminalSurfaceController?
    private let icon = NSImageView()
    private let label = NSTextField(wrappingLabelWithString: "")
    private var buttons: [NSButton] = []

    init(kind: Kind, controller: TerminalSurfaceController) {
      self.kind = kind
      self.controller = controller
      super.init(frame: .zero)
      material = .popover
      blendingMode = .withinWindow
      wantsLayer = true
      layer?.masksToBounds = true
      layer?.cornerRadius = 10
      label.font = .preferredFont(forTextStyle: .callout)
      label.maximumNumberOfLines = 3
      label.lineBreakMode = .byTruncatingTail
      addSubview(icon)
      addSubview(label)
      let symbol: String
      switch kind {
      case .readOnly:
        symbol = "eye"
        label.stringValue = String(localized: "Read-only")
        label.font = .preferredFont(forTextStyle: .caption1)
        label.setAccessibilityLabel(String(localized: "Read-only terminal"))
      case .clipboard(let request):
        symbol = "doc.on.clipboard"
        label.stringValue = request.confirmationText
        addButton("Copy", action: #selector(copyRequest), prominent: true)
        addButton("Ignore", action: #selector(ignoreRequest))
      case .error(let message):
        symbol = "exclamationmark.triangle.fill"
        icon.contentTintColor = .systemOrange
        label.stringValue = message
        addButton("Dismiss", action: #selector(dismissError))
      }
      icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      icon.setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override var isFlipped: Bool { true }

    private func addButton(
      _ title: LocalizedStringResource, action: Selector, prominent: Bool = false
    ) {
      let button = NSButton(title: String(localized: title), target: self, action: action)
      button.bezelStyle = prominent ? .push : .rounded
      if prominent { button.bezelColor = .controlAccentColor }
      buttons.append(button)
      addSubview(button)
    }

    func enableButtons(_ enabled: Bool) {
      for button in buttons where button.isEnabled != enabled { button.isEnabled = enabled }
    }

    @objc private func copyRequest() {
      guard case .clipboard(let request) = kind, controller?.pendingClipboard?.id == request.id,
        let page = unsafe superview, unsafe controller?.view.superview === page
      else { return }
      controller?.acceptPendingClipboard()
    }

    @objc private func ignoreRequest() {
      guard case .clipboard(let request) = kind, controller?.pendingClipboard?.id == request.id,
        let page = unsafe superview, unsafe controller?.view.superview === page
      else { return }
      controller?.declinePendingClipboard()
    }

    @objc private func dismissError() {
      guard case .error(let text) = kind, controller?.lastError == text,
        let page = unsafe superview, unsafe controller?.view.superview === page
      else { return }
      controller?.clearError()
    }

    func size(for width: CGFloat) -> CGSize { arrange(width: width, place: false) }

    override func layout() {
      super.layout()
      _ = arrange(width: bounds.width, place: true)
    }

    private func arrange(width available: CGFloat, place: Bool) -> CGSize {
      let badge = kind == .readOnly
      let inset: CGFloat = badge ? 6 : 10
      let gap: CGFloat = 6
      let glyph: CGFloat = 14
      let width =
        badge
        ? min(available, 2 * inset + glyph + gap + label.intrinsicContentSize.width) : available
      let inner = max(0, width - 2 * inset)
      let sizes = buttons.map(\.intrinsicContentSize)
      let actions =
        sizes.reduce(CGFloat.zero) { $0 + $1.width } + CGFloat(max(0, sizes.count - 1)) * gap
      let wrap = !buttons.isEmpty && inner - actions - glyph - 2 * gap < 64
      let textWidth = max(0, inner - glyph - gap - (wrap || buttons.isEmpty ? 0 : actions + gap))
      let measured =
        label.cell?.cellSize(forBounds: CGRect(x: 0, y: 0, width: max(1, textWidth), height: 4096))
        .height ?? 0
      let textHeight = min(ceil(measured), 3 * ceil(label.font?.boundingRectForFont.height ?? 16))
      let buttonsHeight = sizes.map(\.height).max() ?? 0
      let firstHeight = max(glyph, textHeight, wrap ? 0 : buttonsHeight)
      let vInset: CGFloat = badge ? 3 : 8
      let height = vInset * 2 + firstHeight + (wrap ? gap + buttonsHeight : 0)
      if place {
        func set(
          _ view: NSView, leading: CGFloat, top: CGFloat, width itemWidth: CGFloat, height: CGFloat
        ) {
          let left =
            userInterfaceLayoutDirection == .rightToLeft ? width - leading - itemWidth : leading
          view.frame = CGRect(x: left, y: top, width: itemWidth, height: height)
        }
        set(
          icon, leading: inset, top: vInset + (firstHeight - glyph) / 2, width: glyph, height: glyph
        )
        set(
          label, leading: inset + glyph + gap, top: vInset + (firstHeight - textHeight) / 2,
          width: textWidth, height: textHeight)
        var buttonLeft = max(inset, width - inset - actions)
        for (button, size) in zip(buttons, sizes) {
          let buttonTop =
            wrap ? vInset + firstHeight + gap : vInset + (firstHeight - size.height) / 2
          set(button, leading: buttonLeft, top: buttonTop, width: size.width, height: size.height)
          buttonLeft += size.width + gap
        }
      }
      return CGSize(width: width, height: height)
    }
  }
#endif
