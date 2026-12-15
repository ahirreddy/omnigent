#if os(macOS)
  import AppKit
  import OmnigentPlatform

  struct MacGridPaneBar: NativeControlConfiguration {
    let source: SessionGridPaneBar

    typealias Coordinator = Void
    typealias Control = Bar
    func makeControl(context: Context) -> Bar { Bar() }
    func refresh(_ view: Bar, context: Context) { view.show(source, in: context.environment) }
    func measure(_ proposal: ControlSizeLimit, control nsView: Bar, context: Context) -> CGSize? {
      let width = proposal.width.flatMap { $0.isFinite ? $0 : nil }
      return CGSize(width: width ?? nsView.intrinsicContentSize.width, height: 24)
    }

    final class Bar: NSView {
      private let title = MacGridPaneTitle()
      private let mode = ActionButton()
      private let expand = ActionButton()
      private let remove = ActionButton()
      private var rtl = false
      private var fill = NSColor.clear
      private var source: SessionGridPaneBar?

      override init(frame: NSRect) {
        super.init(frame: frame)
        for view in [title, mode, expand, remove] { addSubview(view) }
        mode.target = self
        mode.action = #selector(toggleMode)
        expand.target = self
        expand.action = #selector(openSession)
        remove.target = self
        remove.action = #selector(removeSession)
        setAccessibilityElement(false)
        setAccessibilityChildren([title, mode, expand, remove])
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

      func show(_ source: SessionGridPaneBar, in environment: NativeViewContext) {
        self.source = source
        let oldWidth = intrinsicContentSize.width
        let locale = environment.locale
        let title = source.cell.title
        let accent = NativeColor.systemAccent.resolved(in: environment)
        self.title.show(source, in: environment)
        let newFill = source.focused ? accent.withAlphaComponent(0.16) : .clear
        if newFill != fill {
          fill = newFill
          needsDisplay = true
        }
        let direction = environment.layoutDirection == .rightToLeft
        if rtl != direction {
          rtl = direction
          needsLayout = true
        }
        if mode.isHidden != (source.mode == nil) {
          mode.isHidden = source.mode == nil
          needsLayout = true
        }
        if let current = source.mode {
          mode.show(
            current == .terminal ? "bubble.left" : "terminal",
            label: current == .terminal
              ? String(localized: "Chat", locale: locale)
              : String(localized: "Terminal", locale: locale),
            id: "grid-pane-mode-\(source.cell.id)", color: accent)
        }
        expand.show(
          "arrow.up.left.and.arrow.down.right",
          label: String(localized: "Open Full Screen", locale: locale),
          id: "grid-pane-expand-\(source.cell.id)", color: accent)
        remove.show(
          "xmark", label: String(localized: "Remove \(title) from Grid", locale: locale),
          id: "grid-pane-remove-\(source.cell.id)", color: accent)
        remove.toolTip = String(localized: "Remove \(title) from this grid", locale: locale)
        if oldWidth != intrinsicContentSize.width {
          invalidateIntrinsicContentSize()
          needsLayout = true
        }
      }

      override var intrinsicContentSize: NSSize {
        NSSize(
          width: 16 + title.idealWidth + 8 + 17 + 8 + 15 + (mode.isHidden ? 0 : 27), height: 24)
      }

      override func layout() {
        super.layout()
        var trailing = max(0, bounds.width - 8)
        func frame(leading: CGFloat, width: CGFloat, height: CGFloat) -> CGRect {
          CGRect(
            x: rtl ? bounds.width - leading - width : leading,
            y: floor((bounds.height - height) / 2), width: width, height: height)
        }
        for (button, width, height) in [
          (remove, CGFloat(15), CGFloat(13)), (expand, 17, 15), (mode, 19, 14),
        ] where !button.isHidden {
          let width = min(width, trailing)
          trailing -= width
          button.frame = frame(leading: trailing, width: width, height: height)
          trailing = max(0, trailing - 8)
        }
        let width = min(title.idealWidth, max(0, trailing - 8))
        title.frame = frame(leading: min(8, bounds.width), width: width, height: 16)
      }

      override func draw(_ dirtyRect: NSRect) {
        fill.setFill()
        bounds.fill()
      }

      @objc private func toggleMode() {
        guard let source, let mode = source.mode else { return }
        source.switchMode(mode == .terminal ? .chat : .terminal)
      }
      @objc private func openSession() { source?.expand() }
      @objc private func removeSession() { source?.remove() }
    }

    private final class ActionButton: MacPressButton {
      private var symbol: String?

      override init(frame: NSRect) {
        super.init(frame: frame)
        cell = AccessibleCell(textCell: "")
        isBordered = false
        imagePosition = .imageOnly
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

      func show(_ name: String, label: String, id: String, color: NSColor) {
        if symbol != name {
          symbol = name
          image = MacTabFaceView.symbol(name, size: 13)
        }
        if contentTintColor != color { contentTintColor = color }
        if accessibilityLabel() != label {
          setAccessibilityLabel(label)
          cell?.setAccessibilityLabel(label)
        }
        if accessibilityIdentifier() != id {
          setAccessibilityIdentifier(id)
          cell?.setAccessibilityIdentifier(id)
        }
      }
    }
  }
#endif
