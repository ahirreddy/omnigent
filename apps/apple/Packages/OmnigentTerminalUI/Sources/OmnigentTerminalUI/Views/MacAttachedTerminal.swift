#if os(macOS)
  import AppKit
  import OmnigentPlatform

  /// Hosts the cached Ghostty surface and its native controls in a session or shell tab.
  final class MacTerminalPage: NSView {
    private weak var controller: TerminalSurfaceController?
    private let links = TerminalLinkHandler()
    private var readOnly: MacTerminalNotice?
    private var finder: TerminalFindBar?
    private var consent: MacTerminalNotice?
    private var error: MacTerminalNotice?
    private var status: MacTerminalStatusView?
    private var backgroundAppearance: TerminalAppearance?

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(
      _ next: TerminalSurfaceController, opener: TerminalLinkOpener?, environment: NativeViewContext
    ) {
      if controller !== next {
        unmount()
        controller = next
        if !bounds.isEmpty { next.view.frame = bounds }
        addSubview(next.view, positioned: .below, relativeTo: nil)
        needsLayout = true
      } else if unsafe next.view.superview == nil {
        addSubview(next.view, positioned: .below, relativeTo: nil)
        needsLayout = true
      }
      guard unsafe next.view.superview === self else { return }
      links.bind(to: next, opener: opener)
      let title = next.title ?? String(localized: "Terminal")
      if accessibilityLabel() != title { setAccessibilityLabel(title) }
      let appearance = next.runtime.appearance
      if backgroundAppearance != appearance {
        backgroundAppearance = appearance
        layer?.backgroundColor = appearance.color(for: .background).cgColor
      }
      let direction: NSUserInterfaceLayoutDirection =
        environment.layoutDirection == .rightToLeft ? .rightToLeft : .leftToRight
      if userInterfaceLayoutDirection != direction {
        userInterfaceLayoutDirection = direction
        needsLayout = true
      }
      let enabled = environment.isEnabled
      readOnly = notice(
        next.state == .attached(readOnly: true) ? .readOnly : nil,
        replacing: readOnly, controller: next, enabled: enabled)
      if next.search != nil {
        let bar = finder ?? TerminalFindBar(frame: .zero)
        bar.apply(next, direction: direction, enabled: enabled)
        if finder == nil {
          finder = bar
          insertNotice(bar)
        }
      } else if let finder {
        finder.removeFromSuperview()
        self.finder = nil
        needsLayout = true
      }
      let request = next.pendingClipboard.map(MacTerminalNotice.Kind.clipboard)
      consent = notice(request, replacing: consent, controller: next, enabled: enabled)
      error = notice(
        next.lastError.map(MacTerminalNotice.Kind.error), replacing: error,
        controller: next, enabled: enabled)
      showStatus(next, enabled: enabled)
    }

    private func notice(
      _ kind: MacTerminalNotice.Kind?, replacing current: MacTerminalNotice?,
      controller: TerminalSurfaceController, enabled: Bool
    ) -> MacTerminalNotice? {
      if current?.kind == kind {
        current?.enableButtons(enabled)
        return current
      }
      current?.removeFromSuperview()
      needsLayout = true
      guard let kind else { return nil }
      let view = MacTerminalNotice(kind: kind, controller: controller)
      view.enableButtons(enabled)
      insertNotice(view)
      return view
    }

    private func insertNotice(_ view: NSView) {
      addSubview(view, positioned: status == nil ? .above : .below, relativeTo: status)
      needsLayout = true
    }

    private func showStatus(_ controller: TerminalSurfaceController, enabled: Bool) {
      switch controller.state {
      case .idle, .attached:
        status?.show(.idle, wasAttached: false, retry: {})
        status?.removeFromSuperview()
        status = nil
      default:
        let view = status ?? MacTerminalStatusView(frame: bounds)
        if status == nil {
          status = view
          addSubview(view)
        }
        view.isRetryEnabled = enabled
        view.show(controller.state, wasAttached: controller.wasAttached) { [weak self] in
          guard let self, let controller = self.controller,
            unsafe controller.view.superview === self
          else { return }
          if case .reconnecting = controller.state {
            controller.connection?.foreground()
          } else {
            controller.connection?.start()
          }
        }
      }
    }

    func unmount() {
      links.unbind(from: controller)
      if let surface = controller?.view, unsafe surface.superview === self {
        surface.removeFromSuperview()
      }
      controller = nil
      status?.show(.idle, wasAttached: false, retry: {})
      for view in [readOnly, finder, consent, error, status] as [NSView?] {
        view?.removeFromSuperview()
      }
      readOnly = nil
      finder = nil
      consent = nil
      error = nil
      status = nil
    }

    override func layout() {
      super.layout()
      guard let surface = controller?.view, unsafe surface.superview === self else { return }
      if !bounds.isEmpty, surface.frame != bounds { surface.frame = bounds }
      if let status, status.frame != bounds { status.frame = bounds }
      let inset = min(8, bounds.width / 2)
      let width = max(0, bounds.width - 2 * inset)
      var top: CGFloat = 8
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      for case let view? in [readOnly, finder, consent, error] as [NSView?] {
        let size: CGSize
        let left: CGFloat
        if let notice = view as? MacTerminalNotice {
          size = notice.size(for: width)
          left = notice === readOnly && !rtl ? bounds.width - inset - size.width : inset
          notice.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        } else {
          size = CGSize(width: min(420, width), height: view.fittingSize.height)
          left = (bounds.width - size.width) / 2
        }
        let frame = CGRect(origin: CGPoint(x: left, y: top), size: size)
        if view.frame != frame { view.frame = frame }
        top = frame.maxY + 8
      }
    }
  }

  // MARK: - Notices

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

  // MARK: - Status view

  final class MacTerminalStatusView: NSView {
    private enum Presentation: Equatable {
      case quiet, connecting
      case reconnecting(wasAttached: Bool)
      case card(TerminalStatusCard)

      init(_ state: TerminalConnectionState, wasAttached: Bool) {
        switch state {
        case .idle, .attached: self = .quiet
        case .connecting: self = .connecting
        case .reconnecting: self = .reconnecting(wasAttached: wasAttached)
        case .closed, .failed: self = TerminalStatusCard(state).map(Self.card) ?? .quiet
        }
      }
    }

    private var presentation = Presentation.quiet
    private var grace: Task<Void, Never>?
    private var panel: NSVisualEffectView?
    private var retryAction: (() -> Void)?
    private weak var retryButton: NSButton?
    var isRetryEnabled = true {
      didSet {
        if isRetryEnabled != oldValue { retryButton?.isEnabled = isRetryEnabled }
      }
    }

    func show(_ state: TerminalConnectionState, wasAttached: Bool, retry: @escaping () -> Void) {
      retryAction = retry
      let next = Presentation(state, wasAttached: wasAttached)
      guard next != presentation else { return }
      presentation = next
      updatePresentation()
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if case .reconnecting(wasAttached: true) = presentation { updatePresentation() }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      guard let hit = super.hitTest(point), hit is NSButton else { return nil }
      return hit
    }

    private func updatePresentation() {
      grace?.cancel()
      grace = nil
      panel?.removeFromSuperview()
      panel = nil
      retryButton = nil
      switch presentation {
      case .quiet: break
      case .connecting:
        let label = NSTextField(labelWithString: String(localized: "Connecting…"))
        install([spinner(small: false), label], spacing: 8, padding: 14, radius: 12)
      case .reconnecting(wasAttached: false):
        showReconnect()
      case .reconnecting(wasAttached: true):
        guard unsafe window != nil else { return }
        grace = Task { [weak self] in
          do { try await Task.sleep(for: HostReconnectNotice.gracePeriod) } catch { return }
          self?.showReconnect()
        }
      case .card(let card):
        showCard(card)
      }
    }

    private func showReconnect() {
      let label = NSTextField(
        wrappingLabelWithString: String(localized: "Reconnecting to the host…"))
      label.font = .preferredFont(forTextStyle: .callout)
      let retry = button(String(localized: "Retry"))
      install(
        [spinner(small: true), label, retry], spacing: 8, padding: 8, radius: 18, atBottom: true)
    }

    private func showCard(_ card: TerminalStatusCard) {
      let icon = NSImageView()
      icon.image = NSImage(systemSymbolName: card.symbol, accessibilityDescription: nil)
      icon.symbolConfiguration = NSImage.SymbolConfiguration(textStyle: .title2)
      icon.contentTintColor = .secondaryLabelColor
      icon.setAccessibilityElement(false)
      let title = NSTextField(wrappingLabelWithString: card.title)
      title.font = .preferredFont(forTextStyle: .headline)
      title.alignment = .center
      let detail = NSTextField(wrappingLabelWithString: card.detail)
      detail.font = .preferredFont(forTextStyle: .callout)
      detail.textColor = .secondaryLabelColor
      detail.alignment = .center
      var elements: [NSView] = [icon, title, detail]
      if card.canRetry {
        let retry = button(String(localized: "Reattach"))
        retry.bezelColor = .controlAccentColor
        retry.setAccessibilityIdentifier("terminal-reattach")
        retry.cell?.setAccessibilityIdentifier("terminal-reattach")
        elements.append(retry)
      }
      install(elements, spacing: 10, padding: 20, radius: 14, isCard: true)
    }

    private func install(
      _ elements: [NSView], spacing: CGFloat, padding: CGFloat, radius: CGFloat,
      atBottom: Bool = false, isCard: Bool = false
    ) {
      let backdrop = NSVisualEffectView()
      backdrop.material = .popover
      backdrop.blendingMode = .withinWindow
      backdrop.wantsLayer = true
      backdrop.layer?.cornerRadius = radius
      backdrop.layer?.masksToBounds = true
      backdrop.setAccessibilityElement(true)
      backdrop.setAccessibilityRole(.group)
      if isCard { backdrop.setAccessibilityIdentifier("terminal-status-card") }
      backdrop.translatesAutoresizingMaskIntoConstraints = false
      addSubview(backdrop)

      let stack = NSStackView(views: elements)
      stack.orientation = atBottom ? .horizontal : .vertical
      stack.alignment = atBottom ? .centerY : .centerX
      stack.detachesHiddenViews = false
      stack.spacing = spacing
      stack.edgeInsets = NSEdgeInsets(top: padding, left: padding, bottom: padding, right: padding)
      stack.translatesAutoresizingMaskIntoConstraints = false
      backdrop.addSubview(stack)

      var constraints = [
        stack.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor),
        stack.topAnchor.constraint(equalTo: backdrop.topAnchor),
        stack.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor),
        backdrop.centerXAnchor.constraint(equalTo: centerXAnchor),
        backdrop.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor),
        atBottom
          ? backdrop.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12)
          : backdrop.centerYAnchor.constraint(equalTo: centerYAnchor),
      ]
      if isCard {
        let ideal = backdrop.widthAnchor.constraint(equalToConstant: 360)
        ideal.priority = .defaultHigh
        constraints.append(ideal)
        for label in elements.compactMap({ $0 as? NSTextField }) {
          constraints.append(
            label.widthAnchor.constraint(
              lessThanOrEqualTo: backdrop.widthAnchor, constant: -2 * padding))
        }
      }
      NSLayoutConstraint.activate(constraints)
      panel = backdrop
    }

    private func spinner(small: Bool) -> NSProgressIndicator {
      let indicator = NSProgressIndicator()
      indicator.style = .spinning
      indicator.controlSize = small ? .small : .regular
      indicator.setAccessibilityElement(false)
      indicator.startAnimation(nil)
      return indicator
    }

    private func button(_ title: String) -> NSButton {
      let button = NSButton(title: title, target: self, action: #selector(retry(_:)))
      button.bezelStyle = .push
      button.isEnabled = isRetryEnabled
      retryButton = button
      return button
    }

    @objc private func retry(_ sender: NSButton) {
      guard isRetryEnabled, sender === retryButton else { return }
      retryAction?()
    }
  }

  // MARK: - Find bar

  /// Find in the terminal's screen and scrollback, backed by Ghostty's search.
  final class TerminalFindBar: NSVisualEffectView, NSTextFieldDelegate {
    private let field = NSTextField()
    private let count = NSTextField(labelWithString: "")
    private let controls = NSStackView()
    private weak var controller: TerminalSurfaceController?

    override init(frame: NSRect) {
      super.init(frame: frame)
      material = .popover
      blendingMode = .withinWindow
      wantsLayer = true
      layer?.cornerRadius = 10
      layer?.masksToBounds = true

      let icon = NSImageView()
      icon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
      icon.contentTintColor = .secondaryLabelColor
      icon.setAccessibilityElement(false)
      field.isBordered = false
      field.drawsBackground = false
      field.usesSingleLineMode = true
      field.placeholderString = String(localized: "Find")
      field.setAccessibilityLabel(String(localized: "Find in terminal"))
      field.delegate = self
      field.setContentHuggingPriority(.defaultLow, for: .horizontal)
      field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      let caption = NSFont.preferredFont(forTextStyle: .caption1)
      count.font = .monospacedDigitSystemFont(ofSize: caption.pointSize, weight: .regular)
      count.textColor = .secondaryLabelColor
      count.lineBreakMode = .byTruncatingTail

      controls.orientation = .horizontal
      controls.alignment = .centerY
      controls.spacing = 8
      controls.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
      for view in [icon, field, count] as [NSView] { controls.addArrangedSubview(view) }
      addButton("Previous match", symbol: "chevron.up", action: #selector(previous))
      addButton("Next match", symbol: "chevron.down", action: #selector(next))
      addButton("Close find", symbol: "xmark", action: #selector(closeFind))
      controls.translatesAutoresizingMaskIntoConstraints = false
      addSubview(controls)
      NSLayoutConstraint.activate([
        controls.leadingAnchor.constraint(equalTo: leadingAnchor),
        controls.trailingAnchor.constraint(equalTo: trailingAnchor),
        controls.topAnchor.constraint(equalTo: topAnchor),
        controls.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func addButton(_ label: LocalizedStringResource, symbol: String, action: Selector) {
      let title = String(localized: label)
      let button = NSButton()
      button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      button.imagePosition = .imageOnly
      button.isBordered = false
      button.bezelStyle = .inline
      button.toolTip = title
      button.setAccessibilityLabel(title)
      button.target = self
      button.action = action
      controls.addArrangedSubview(button)
    }

    func apply(
      _ controller: TerminalSurfaceController, direction: NSUserInterfaceLayoutDirection,
      enabled: Bool
    ) {
      if controls.userInterfaceLayoutDirection != direction {
        controls.userInterfaceLayoutDirection = direction
      }
      self.controller = controller
      let search = controller.search
      let needle = search?.needle ?? ""
      if field.stringValue != needle,
        (field.currentEditor() as? NSTextView)?.hasMarkedText() != true
      {
        field.stringValue = needle
      }
      let label = search?.matchText
      if count.stringValue != (label ?? "") { count.stringValue = label ?? "" }
      if count.isHidden != (label == nil) { count.isHidden = label == nil }
      for case let control as NSControl in controls.arrangedSubviews
      where control.isEnabled != enabled {
        control.isEnabled = enabled
      }
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard let window = unsafe window else { return }
      RunLoop.main.perform { [weak self, weak window] in
        MainActor.assumeIsolated {
          guard let self, let window, unsafe self.window === window,
            self.controller?.search != nil, !self.isHiddenOrHasHiddenAncestor,
            self.field.isEnabled
          else { return }
          window.makeFirstResponder(self.field)
        }
      }
    }

    func controlTextDidChange(_ notification: Notification) {
      guard (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
      controller?.updateSearch(field.stringValue)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
      if event.type == .keyDown, modifiers == .command || modifiers == [.command, .shift],
        event.charactersIgnoringModifiers?.lowercased() == "g", field.isEnabled,
        let responder = unsafe window?.firstResponder as? NSView,
        responder === field.currentEditor() || responder.isDescendant(of: self),
        (field.currentEditor() as? NSTextView)?.hasMarkedText() != true
      {
        controller?.searchNext(backwards: modifiers.contains(.shift))
        return true
      }
      return super.performKeyEquivalent(with: event)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector)
      -> Bool
    {
      guard !textView.hasMarkedText() else { return false }
      switch command {
      case #selector(NSResponder.insertNewline(_:)):
        next()
      case #selector(NSResponder.cancelOperation(_:)):
        closeFind()
      default:
        return false
      }
      return true
    }

    @objc private func previous() { controller?.searchNext(backwards: true) }
    @objc private func next() { controller?.searchNext() }
    override func cancelOperation(_ sender: Any?) { closeFind() }

    @objc private func closeFind() {
      guard let controller else { return }
      if let window = unsafe window, unsafe controller.view.window === window {
        window.makeFirstResponder(controller.view)
      }
      controller.endSearch()
    }
  }
#endif
