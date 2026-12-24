import OmnigentPlatform

#if os(macOS)
  import AppKit
  typealias MacTerminalPage = AttachedTerminalView
  typealias MacTerminalStatusView = TerminalStatusOverlay
#else
  import UIKit
#endif

private func parentView(of view: NativeView) -> NativeView? {
  #if os(macOS)
    unsafe view.superview
  #else
    view.superview
  #endif
}

private func makeTerminalActionButton(
  _ title: String, id: String? = nil, prominent: Bool = false,
  perform: (@MainActor () -> Void)? = nil
) -> NativeButton {
  let button = NativeButton(title, role: prominent ? .primary : .standard, id: id, pressed: perform)
  #if os(macOS)
    if prominent {
      button.keyEquivalent = ""
      button.bezelColor = .controlAccentColor
    }
  #endif
  return button
}

/// Hosts a Ghostty terminal surface and its read-only, find, clipboard, error, and status chrome.
final class AttachedTerminalView: NativeLayoutView {
  private weak var controller: TerminalSurfaceController?
  private let links = TerminalLinkHandler()
  private var readOnly: TerminalNoticeBanner?
  private var finder: TerminalFindBar?
  private var consent: TerminalNoticeBanner?
  private var error: TerminalNoticeBanner?
  private var status: TerminalStatusOverlay?
  private var backgroundAppearance: TerminalAppearance?
  #if os(iOS)
    private var restoresSurfaceFocus = false
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      configureAccessibility(role: .group, isElement: true)
    #else
      accessibilityContainerType = .semanticGroup
    #endif
  }

  func show(
    _ next: TerminalSurfaceController, opener: TerminalLinkOpener?, context: NativeViewContext
  ) {
    if controller !== next {
      unmount()
      controller = next
      // Seed the renderer before layout; only a laid-out grid belongs on the wire.
      if !bounds.isEmpty || next.gridSize == nil { next.view.frame = bounds }
      insertSurface(next.view)
    } else if parentView(of: next.view) == nil {
      insertSurface(next.view)
    }
    guard parentView(of: next.view) === self else { return }
    links.bind(to: next, opener: opener)
    configureAccessibility(label: next.title ?? String(localized: "Terminal"))
    let appearance = next.runtime.appearance
    if backgroundAppearance != appearance {
      backgroundAppearance = appearance
      setSurface(background: appearance.color(for: .background))
    }
    #if os(macOS)
      let direction: NSUserInterfaceLayoutDirection =
        context.layoutDirection == .rightToLeft ? .rightToLeft : .leftToRight
      if userInterfaceLayoutDirection != direction {
        userInterfaceLayoutDirection = direction
        requestLayout()
      }
    #else
      isUserInteractionEnabled = context.isEnabled
    #endif
    let enabled = context.isEnabled
    readOnly = notice(
      next.state == .attached(readOnly: true) ? .readOnly : nil,
      replacing: readOnly, controller: next, enabled: enabled)
    showFind(next, enabled: enabled)
    consent = notice(
      next.pendingClipboard.map(TerminalNoticeBanner.Kind.clipboard),
      replacing: consent, controller: next, enabled: enabled)
    error = notice(
      next.lastError.map(TerminalNoticeBanner.Kind.error),
      replacing: error, controller: next, enabled: enabled)
    showStatus(next, enabled: enabled)
  }

  func unmount() {
    links.unbind(from: controller)
    if let surface = controller?.view, parentView(of: surface) === self {
      surface.removeFromSuperview()
    }
    controller = nil
    status?.show(.idle, wasAttached: false, retry: {})
    finder?.detach()
    for view in [readOnly, finder, consent, error, status] as [NativeView?] {
      view?.removeFromSuperview()
    }
    readOnly = nil
    finder = nil
    consent = nil
    error = nil
    status = nil
  }

  override func arrange(in rect: CGRect) {
    guard let surface = controller?.view, parentView(of: surface) === self else { return }
    if !rect.isEmpty { surface.place(in: rect) }
    #if os(macOS)
      let safe = rect
    #else
      let safe = rect.inset(by: safeAreaInsets)
    #endif
    status?.place(in: safe)
    let inset = min(8, safe.width / 2)
    let width = max(0, safe.width - 2 * inset)
    var top = safe.minY + 8
    let rtl = isLayoutRightToLeft
    for case let view? in [readOnly, finder, consent, error] as [NativeView?] {
      #if os(macOS)
        view.userInterfaceLayoutDirection = userInterfaceLayoutDirection
      #endif
      let size: CGSize
      let left: CGFloat
      if let notice = view as? TerminalNoticeBanner {
        size = notice.preferredSize(in: .init(width: width))
        left = notice === readOnly && !rtl ? safe.maxX - inset - size.width : safe.minX + inset
      } else {
        let barWidth = min(420, width)
        size = CGSize(width: barWidth, height: view.contentSizeThatFits(width: barWidth).height)
        left = safe.minX + (safe.width - size.width) / 2
      }
      view.place(x: left, y: top, width: size.width, height: size.height)
      top = view.frame.maxY + 8
    }
  }

  private func notice(
    _ kind: TerminalNoticeBanner.Kind?, replacing current: TerminalNoticeBanner?,
    controller: TerminalSurfaceController, enabled: Bool
  ) -> TerminalNoticeBanner? {
    if current?.kind == kind {
      current?.enableButtons(enabled)
      return current
    }
    current?.removeFromSuperview()
    requestLayout()
    guard let kind else { return nil }
    let view = TerminalNoticeBanner(kind: kind, controller: controller)
    view.enableButtons(enabled)
    insertNotice(view)
    return view
  }

  private func showFind(_ controller: TerminalSurfaceController, enabled: Bool) {
    guard controller.search != nil else {
      guard let finder else { return }
      #if os(iOS)
        if finder.isEditing {
          if restoresSurfaceFocus, window?.isKeyWindow == true {
            _ = controller.view.becomeFirstResponder()
          } else {
            UIView.performWithoutAnimation { finder.resignSearchFocus() }
          }
        }
      #endif
      finder.detach()
      finder.removeFromSuperview()
      self.finder = nil
      requestLayout()
      return
    }
    let bar = finder ?? makeFindBar(for: controller)
    #if os(macOS)
      bar.userInterfaceLayoutDirection = userInterfaceLayoutDirection
    #endif
    bar.apply(controller, enabled: enabled)
  }

  private func makeFindBar(for controller: TerminalSurfaceController) -> TerminalFindBar {
    #if os(iOS)
      restoresSurfaceFocus = controller.view.isFirstResponder
    #endif
    let bar = TerminalFindBar()
    finder = bar
    insertNotice(bar)
    #if os(iOS)
      bar.focusField()
    #endif
    return bar
  }

  private func showStatus(_ controller: TerminalSurfaceController, enabled: Bool) {
    switch controller.state {
    case .idle, .attached:
      status?.show(.idle, wasAttached: false, retry: {})
      status?.removeFromSuperview()
      status = nil
    default:
      let view = status ?? TerminalStatusOverlay(frame: bounds)
      if status == nil {
        status = view
        addSubview(view)
      }
      view.isRetryEnabled = enabled
      view.show(controller.state, wasAttached: controller.wasAttached) { [weak self] in
        guard let self, let controller = self.controller, parentView(of: controller.view) === self
        else { return }
        if case .reconnecting = controller.state {
          controller.connection?.foreground()
        } else {
          controller.connection?.start()
        }
      }
    }
  }

  private func insertSurface(_ surface: NativeView) {
    #if os(macOS)
      addSubview(surface, positioned: .below, relativeTo: nil)
    #else
      insertSubview(surface, at: 0)
    #endif
    requestLayout()
  }

  private func insertNotice(_ view: NativeView) {
    #if os(macOS)
      addSubview(view, positioned: status == nil ? .above : .below, relativeTo: status)
    #else
      if let status { insertSubview(view, belowSubview: status) } else { addSubview(view) }
    #endif
    requestLayout()
  }
}

// MARK: - Notices

/// A read-only badge, clipboard consent request, or dismissible error above the terminal.
final class TerminalNoticeBanner: NativeBlurSurface {
  enum Kind: Equatable {
    case readOnly
    case clipboard(PendingClipboardWrite)
    case error(String)
  }

  let kind: Kind
  private weak var controller: TerminalSurfaceController?
  private let icon = NativeIcon()
  private let label = NativeLabel(font: .preferredFont(forTextStyle: .callout), lines: 3)
  private var buttons: [NativeButton] = []

  init(kind: Kind, controller: TerminalSurfaceController) {
    self.kind = kind
    self.controller = controller
    super.init(style: .popover, cornerRadius: 10)
    contentView.addSubview(icon)
    contentView.addSubview(label)
    switch kind {
    case .readOnly:
      icon.show(symbol: "eye", pointSize: 13)
      label.value = String(localized: "Read-only")
      label.font = .preferredFont(forTextStyle: .caption1)
      label.configureAccessibility(label: String(localized: "Read-only terminal"))
    case .clipboard(let request):
      icon.show(symbol: "doc.on.clipboard", pointSize: 13)
      label.value = request.confirmationText
      addAction("Copy", prominent: true) { [weak self] in
        if self?.isMounted == true, self?.controller?.pendingClipboard?.id == request.id {
          self?.controller?.acceptPendingClipboard()
        }
      }
      addAction("Ignore") { [weak self] in
        if self?.isMounted == true, self?.controller?.pendingClipboard?.id == request.id {
          self?.controller?.declinePendingClipboard()
        }
      }
    case .error(let message):
      icon.show(symbol: "exclamationmark.triangle.fill", pointSize: 13, tintColor: .systemOrange)
      label.value = message
      addAction("Dismiss") { [weak self] in
        if self?.isMounted == true, self?.controller?.lastError == message {
          self?.controller?.clearError()
        }
      }
    }
  }

  private var isMounted: Bool {
    guard let page = parentView(of: self), let surface = controller?.view else { return false }
    return parentView(of: surface) === page
  }

  private func addAction(
    _ title: LocalizedStringResource, prominent: Bool = false,
    perform: @escaping @MainActor () -> Void
  ) {
    let button = makeTerminalActionButton(
      String(localized: title), prominent: prominent, perform: perform)
    buttons.append(button)
    contentView.addSubview(button)
  }

  func enableButtons(_ enabled: Bool) {
    for button in buttons where button.isEnabled != enabled { button.isEnabled = enabled }
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    arrange(width: limit.width ?? 0, place: false)
  }

  override func arrange(in rect: CGRect) {
    super.arrange(in: rect)
    _ = arrange(width: rect.width, place: true)
  }

  private func arrange(width available: CGFloat, place: Bool) -> CGSize {
    let badge = kind == .readOnly
    let inset: CGFloat = badge ? 6 : 10
    let gap: CGFloat = 6
    let glyph: CGFloat = 14
    let width = badge ? min(available, 2 * inset + glyph + gap + label.lineWidth) : available
    let inner = max(0, width - 2 * inset)
    let sizes = buttons.map { $0.contentSizeThatFits() }
    let actions =
      sizes.reduce(CGFloat.zero) { $0 + $1.width } + CGFloat(max(0, sizes.count - 1)) * gap
    let wrap = !buttons.isEmpty && inner - actions - glyph - 2 * gap < 64
    let textWidth = max(0, inner - glyph - gap - (wrap || buttons.isEmpty ? 0 : actions + gap))
    let textHeight = min(label.height(for: textWidth), 3 * ceil(label.font?.lineHeight ?? 16))
    let buttonsHeight = sizes.map(\.height).max() ?? 0
    let firstHeight = max(glyph, textHeight, wrap ? 0 : buttonsHeight)
    let vInset: CGFloat = badge ? 3 : 8
    if place {
      let rtl = isLayoutRightToLeft
      func set(
        _ view: NativeView, leading: CGFloat, top: CGFloat, width itemWidth: CGFloat,
        height: CGFloat
      ) {
        view.place(
          x: rtl ? width - leading - itemWidth : leading, y: top, width: itemWidth, height: height)
      }
      set(icon, leading: inset, top: vInset + (firstHeight - glyph) / 2, width: glyph, height: glyph)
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
    return CGSize(width: width, height: vInset * 2 + firstHeight + (wrap ? gap + buttonsHeight : 0))
  }
}

// MARK: - Status overlay

/// Connection progress, reconnect pill, or dead-terminal status card over the terminal surface.
final class TerminalStatusOverlay: NativeLayoutView {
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
  private var panel: NativeBlurSurface?
  private var atBottom = false
  private var isCard = false
  private var retryAction: (() -> Void)?
  private weak var retryButton: NativeButton?

  var isRetryEnabled = true {
    didSet { if isRetryEnabled != oldValue { retryButton?.isEnabled = isRetryEnabled } }
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    attachmentDidChange = { [weak self] attached in
      if attached, case .reconnecting(wasAttached: true) = self?.presentation {
        self?.updatePresentation()
      }
    }
  }

  deinit { grace?.cancel() }

  func show(_ state: TerminalConnectionState, wasAttached: Bool, retry: @escaping () -> Void) {
    retryAction = retry
    let next = Presentation(state, wasAttached: wasAttached)
    guard next != presentation else { return }
    presentation = next
    updatePresentation()
  }

  override func arrange(in rect: CGRect) {
    guard let panel else { return }
    let maxWidth = max(0, min(360, rect.width - 16))
    let width = isCard ? maxWidth : min(maxWidth, panel.contentSizeThatFits(width: nil).width)
    let height = panel.contentSizeThatFits(width: width).height
    let top =
      atBottom ? max(rect.minY, rect.maxY - height - 12) : floor(rect.minY + (rect.height - height) / 2)
    panel.place(x: floor(rect.minX + (rect.width - width) / 2), y: top, width: width, height: height)
  }

  #if os(macOS)
    override func hitTest(_ point: NSPoint) -> NSView? {
      guard let hit = super.hitTest(point), hit is NSButton else { return nil }
      return hit
    }
  #else
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      let hit = super.hitTest(point, with: event)
      return hit === self ? nil : hit
    }
  #endif

  private func updatePresentation() {
    grace?.cancel()
    grace = nil
    panel?.removeFromSuperview()
    panel = nil
    retryButton = nil
    switch presentation {
    case .quiet: break
    case .connecting:
      let stack = NativeStack(
        .vertical, spacing: 8, insets: .init(14), alignment: .center,
        views: [NativeSpinner(size: .regular), NativeLabel(String(localized: "Connecting…"))])
      install(stack: stack, radius: 12)
    case .reconnecting(wasAttached: false):
      showReconnect()
    case .reconnecting(wasAttached: true):
      guard isAttachedToWindow else { return }
      grace = Task { [weak self] in
        do { try await Task.sleep(for: HostReconnectNotice.gracePeriod) } catch { return }
        self?.showReconnect()
      }
    case .card(let card):
      showCard(card)
    }
  }

  private func showReconnect() {
    let label = NativeLabel(
      String(localized: "Reconnecting to the host…"), font: .preferredFont(forTextStyle: .callout))
    let stack = NativeStack(.horizontal, spacing: 8, insets: .init(8), alignment: .center)
    stack.append(NativeSpinner(size: .small))
    stack.append(label, share: 1)
    stack.append(makeRetryButton(String(localized: "Retry"), prominent: false))
    install(stack: stack, radius: 18, atBottom: true)
  }

  private func showCard(_ card: TerminalStatusCard) {
    let icon = NativeIcon(
      symbol: card.symbol, pointSize: NativeFont.preferredFont(forTextStyle: .title2).pointSize)
    let title = NativeLabel(card.title, font: .preferredFont(forTextStyle: .headline))
    title.align(.center)
    let detail = NativeLabel(
      card.detail, font: .preferredFont(forTextStyle: .callout), secondary: true)
    detail.align(.center)
    var elements: [NativeView] = [icon, title, detail]
    if card.canRetry {
      elements.append(
        makeRetryButton(String(localized: "Reattach"), id: "terminal-reattach", prominent: true))
    }
    let stack = NativeStack(
      .vertical, spacing: 10, insets: .init(20), alignment: .center, views: elements)
    install(stack: stack, radius: 14, isCard: true)
  }

  private func install(
    stack: NativeStack, radius: CGFloat, atBottom: Bool = false, isCard: Bool = false
  ) {
    let backdrop = NativeBlurSurface(style: .popover, cornerRadius: radius, content: stack)
    #if os(macOS)
      backdrop.configureAccessibility(
        id: isCard ? "terminal-status-card" : nil, role: .group, isElement: true)
    #else
      backdrop.identify(isCard ? "terminal-status-card" : nil)
    #endif
    self.atBottom = atBottom
    self.isCard = isCard
    panel = backdrop
    addSubview(backdrop)
    requestLayout()
  }

  private func makeRetryButton(
    _ title: String, id: String? = nil, prominent: Bool
  ) -> NativeButton {
    let button = makeTerminalActionButton(title, id: id, prominent: prominent)
    button.isEnabled = isRetryEnabled
    button.onPress = { [weak self, weak button] in
      if let self, self.isRetryEnabled, button === self.retryButton { self.retryAction?() }
    }
    retryButton = button
    return button
  }
}

// MARK: - Find bar

/// Find in the terminal's screen and scrollback, backed by Ghostty's search.
final class TerminalFindBar: NativeBlurSurface {
  private let field = NativeSearchField(
    String(localized: "Find"), label: String(localized: "Find in terminal"))
  private let count = NativeLabel(
    font: .monospacedDigit(size: NativeFont.preferredFont(forTextStyle: .caption1).pointSize),
    secondary: true, lines: 1)
  private let previous = NativeButton(
    String(localized: "Previous match"), symbol: "chevron.up", iconOnly: true)
  private let next = NativeButton(
    String(localized: "Next match"), symbol: "chevron.down", iconOnly: true)
  private let close = NativeButton(
    String(localized: "Close find"), symbol: "xmark", iconOnly: true)
  private let controls = NativeStack(
    .horizontal, spacing: 6, insets: .init(horizontal: 10, vertical: 6), alignment: .center)
  private weak var controller: TerminalSurfaceController?

  init() {
    super.init(style: .popover, cornerRadius: 10, content: controls)
    count.isHidden = true
    controls.append(field, share: 1)
    for view in [count, previous, next, close] as [NativeView] { controls.append(view) }
    field.onChange = { [weak self] text in
      if let self, !self.field.hasMarkedText { self.controller?.updateSearch(text) }
    }
    field.onSubmit = { [weak self] in self?.controller?.searchNext() }
    field.onEscape = { [weak self] in self?.closeFind() }
    previous.onPress = { [weak self] in self?.controller?.searchNext(backwards: true) }
    next.onPress = { [weak self] in self?.controller?.searchNext() }
    close.onPress = { [weak self] in self?.closeFind() }
    #if os(macOS)
      attachmentDidChange = { [weak self] attached in
        guard attached, let self, let window = unsafe self.window else { return }
        RunLoop.main.perform { [weak self, weak window] in
          MainActor.assumeIsolated {
            guard let self, let window, unsafe self.window === window,
              self.controller?.search != nil, !self.isHiddenOrHasHiddenAncestor,
              self.field.isEnabled
            else { return }
            self.field.focus()
          }
        }
      }
    #endif
  }

  func detach() { controller = nil }

  func apply(_ controller: TerminalSurfaceController, enabled: Bool) {
    #if os(macOS)
      if controls.userInterfaceLayoutDirection != userInterfaceLayoutDirection {
        controls.userInterfaceLayoutDirection = userInterfaceLayoutDirection
      }
    #endif
    self.controller = controller
    let search = controller.search
    field.value = search?.needle ?? ""
    let label = search?.matchText
    let changed = count.value != (label ?? "") || count.isHidden != (label == nil)
    count.value = label ?? ""
    count.isHidden = label == nil
    if changed { controls.invalidateMeasurement() }
    if field.isEnabled != enabled { field.isEnabled = enabled }
    for button in [previous, next, close] where button.isEnabled != enabled {
      button.isEnabled = enabled
    }
  }

  private func closeFind() {
    guard let controller else { return }
    #if os(macOS)
      if let window = unsafe window, unsafe controller.view.window === window {
        window.makeFirstResponder(controller.view)
      }
    #endif
    controller.endSearch()
  }

  #if os(macOS)
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
      if event.type == .keyDown, modifiers == .command || modifiers == [.command, .shift],
        event.charactersIgnoringModifiers?.lowercased() == "g", field.isEnabled,
        let responder = unsafe window?.firstResponder as? NSView,
        responder === field.searchField.currentEditor() || responder.isDescendant(of: self),
        !field.hasMarkedText
      {
        controller?.searchNext(backwards: modifiers.contains(.shift))
        return true
      }
      return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) { closeFind() }
  #else
    var isEditing: Bool { field.searchField.isFirstResponder }
    func focusField() { field.focus() }
    func resignSearchFocus() { field.searchField.resignFirstResponder() }

    override var keyCommands: [UIKeyCommand] {
      [
        UIKeyCommand(
          input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(escapeKey))
      ]
    }

    @objc private func escapeKey() { closeFind() }
  #endif
}
