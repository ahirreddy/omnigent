import OmnigentPlatform

#if os(macOS)
  import AppKit
  typealias MacTerminalPage = AttachedTerminalView
  typealias MacTerminalStatusView = TerminalStatusOverlay
#else
  import UIKit
#endif

private func makeTerminalActionButton(
  _ title: String, id: String? = nil, prominent: Bool = false,
  perform: (@MainActor () -> Void)? = nil
) -> NativeButton {
  let button = NativeButton(title, role: prominent ? .primary : .standard, id: id, pressed: perform)
  if prominent { button.disableKeyEquivalent() }
  return button
}

final class AttachedTerminalView: NativeLayoutView {
  private enum NoticeSlot {
    case readOnly
    case consent
    case error
  }
  private weak var controller: TerminalSurfaceController?
  private let links = TerminalLinkHandler()
  private var notices: [NoticeSlot: TerminalNoticeBanner] = [:]
  private var finder: TerminalFindBar?
  private var status: TerminalStatusOverlay?
  private var backgroundAppearance: TerminalAppearance?
  #if os(iOS)
    private var restoresSurfaceFocus = false
  #endif
  override init(frame: CGRect) {
    super.init(frame: frame)
    configureSemanticGroup()
  }
  func show(
    _ next: TerminalSurfaceController, opener: TerminalLinkOpener?, context: NativeViewContext
  ) {
    let isNew = controller !== next
    if isNew {
      unmount()
      controller = next
      // Seed the renderer before layout; only a laid-out grid belongs on the wire.
      if !bounds.isEmpty || next.gridSize == nil { next.view.frame = bounds }
    }
    if isNew || next.view.parentView == nil {
      insertAtBack(next.view)
      requestLayout()
    }
    guard next.view.parentView === self else { return }
    links.bind(to: next, opener: opener)
    configureAccessibility(label: next.title ?? String(localized: "Terminal"))
    let appearance = next.runtime.appearance
    if backgroundAppearance != appearance {
      backgroundAppearance = appearance
      setSurface(background: appearance.color(for: .background))
    }
    applyLayoutDirection(context.layoutDirection)
    setInteractionEnabled(context.isEnabled)
    let enabled = context.isEnabled
    syncNotice(.readOnly, next.state == .attached(readOnly: true) ? .readOnly : nil, next, enabled)
    showFind(next, enabled: enabled)
    syncNotice(.consent, next.pendingClipboard.map { .clipboard($0) }, next, enabled)
    syncNotice(.error, next.lastError.map { .error($0) }, next, enabled)
    showStatus(next, enabled: enabled)
  }
  func unmount() {
    links.unbind(from: controller)
    if let surface = controller?.view, surface.parentView === self { surface.removeFromSuperview() }
    controller = nil
    status?.show(.idle, wasAttached: false, retry: {})
    finder?.detach()
    for view in notices.values { view.removeFromSuperview() }
    notices.removeAll()
    finder?.removeFromSuperview()
    status?.removeFromSuperview()
    finder = nil
    status = nil
  }
  override func arrange(in rect: CGRect) {
    guard let surface = controller?.view, surface.parentView === self else { return }
    if !rect.isEmpty { surface.place(in: rect) }
    let safe = safeContentRect(in: rect)
    status?.place(in: safe)
    let inset = min(8, safe.width / 2)
    let width = max(0, safe.width - 2 * inset)
    var top = safe.minY + 8
    let rtl = isLayoutRightToLeft
    let dir: InterfaceDirection = rtl ? .rightToLeft : .leftToRight
    for case let view? in [notices[.readOnly], finder, notices[.consent], notices[.error]] {
      view.applyLayoutDirection(dir)
      if let notice = view as? TerminalNoticeBanner {
        let size = notice.preferredSize(in: .init(width: width))
        let left =
          notice === notices[.readOnly] && !rtl ? safe.maxX - inset - size.width : safe.minX + inset
        view.place(x: left, y: top, width: size.width, height: size.height)
      } else {
        let barW = min(420, width)
        view.place(
          x: safe.minX + (safe.width - barW) / 2, y: top, width: barW,
          height: view.contentSizeThatFits(width: barW).height)
      }
      top = view.frame.maxY + 8
    }
  }
  private func syncNotice(
    _ slot: NoticeSlot, _ kind: TerminalNoticeBanner.Kind?,
    _ controller: TerminalSurfaceController, _ enabled: Bool
  ) {
    if let current = notices[slot], current.kind == kind {
      current.enableButtons(enabled)
      return
    }
    notices.removeValue(forKey: slot)?.removeFromSuperview()
    requestLayout()
    guard let kind else { return }
    let view = TerminalNoticeBanner(kind: kind, controller: controller)
    view.enableButtons(enabled)
    insert(view, below: status)
    notices[slot] = view
    requestLayout()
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
    if finder == nil {
      #if os(iOS)
        restoresSurfaceFocus = controller.view.isFirstResponder
      #endif
      let bar = TerminalFindBar()
      finder = bar
      insert(bar, below: status)
      requestLayout()
      #if os(iOS)
        bar.focusField()
      #endif
    }
    finder?.applyLayoutDirection(isLayoutRightToLeft ? .rightToLeft : .leftToRight)
    finder?.apply(controller, enabled: enabled)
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
        guard let self, let ctl = self.controller, ctl.view.parentView === self else { return }
        if case .reconnecting = ctl.state {
          ctl.connection?.foreground()
        } else {
          ctl.connection?.start()
        }
      }
    }
  }
}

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
    case .clipboard(let req):
      icon.show(symbol: "doc.on.clipboard", pointSize: 13)
      label.value = req.confirmationText
      addAction("Copy", prominent: true) { [weak self] in self?.handleClipboard(req.id, true) }
      addAction("Ignore") { [weak self] in self?.handleClipboard(req.id, false) }
    case .error(let msg):
      icon.show(symbol: "exclamationmark.triangle.fill", pointSize: 13, tintColor: .systemOrange)
      label.value = msg
      addAction("Dismiss") { [weak self] in
        if self?.isMounted == true, self?.controller?.lastError == msg {
          self?.controller?.clearError()
        }
      }
    }
  }
  private var isMounted: Bool {
    guard let page = parentView, let surface = controller?.view else { return false }
    return surface.parentView === page
  }
  private func handleClipboard(_ id: PendingClipboardWrite.ID, _ accept: Bool) {
    guard isMounted, controller?.pendingClipboard?.id == id else { return }
    if accept {
      controller?.acceptPendingClipboard()
    } else {
      controller?.declinePendingClipboard()
    }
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
    let textW = max(0, inner - glyph - gap - (wrap || buttons.isEmpty ? 0 : actions + gap))
    let textH = min(label.height(for: textW), 3 * ceil(label.font?.lineHeight ?? 16))
    let btnsH = sizes.map(\.height).max() ?? 0
    let rowH = max(glyph, textH, wrap ? 0 : btnsH)
    let vPad: CGFloat = badge ? 3 : 8
    if place {
      let rtl = isLayoutRightToLeft
      func set(_ view: NativeView, _ lead: CGFloat, _ top: CGFloat, _ size: CGSize) {
        view.place(
          x: rtl ? width - lead - size.width : lead, y: top, width: size.width, height: size.height)
      }
      set(icon, inset, vPad + (rowH - glyph) / 2, CGSize(width: glyph, height: glyph))
      let labelSize = CGSize(width: textW, height: textH)
      set(label, inset + glyph + gap, vPad + (rowH - textH) / 2, labelSize)
      var btnX = max(inset, width - inset - actions)
      for (button, size) in zip(buttons, sizes) {
        set(button, btnX, wrap ? vPad + rowH + gap : vPad + (rowH - size.height) / 2, size)
        btnX += size.width + gap
      }
    }
    return CGSize(width: width, height: vPad * 2 + rowH + (wrap ? gap + btnsH : 0))
  }
}

final class TerminalStatusOverlay: NativeLayoutView {
  private enum Presentation: Equatable {
    case quiet
    case connecting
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
    let maxW = max(0, min(360, rect.width - 16))
    let width = isCard ? maxW : min(maxW, panel.contentSizeThatFits(width: nil).width)
    let height = panel.contentSizeThatFits(width: width).height
    let top =
      atBottom
      ? max(rect.minY, rect.maxY - height - 12) : floor(rect.minY + (rect.height - height) / 2)
    let left = floor(rect.minX + (rect.width - width) / 2)
    panel.place(x: left, y: top, width: width, height: height)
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
    case .reconnecting(wasAttached: false): showReconnect()
    case .reconnecting(wasAttached: true):
      guard isAttachedToWindow else { return }
      grace = Task { [weak self] in
        do { try await Task.sleep(for: HostReconnectNotice.gracePeriod) } catch { return }
        self?.showReconnect()
      }
    case .card(let card): showCard(card)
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
    let detail = NativeLabel(
      card.detail, font: .preferredFont(forTextStyle: .callout), secondary: true)
    title.align(.center)
    detail.align(.center)
    var views: [NativeView] = [icon, title, detail]
    if card.canRetry {
      views.append(
        makeRetryButton(String(localized: "Reattach"), id: "terminal-reattach", prominent: true))
    }
    let stack = NativeStack(
      .vertical, spacing: 10, insets: .init(20), alignment: .center, views: views)
    install(stack: stack, radius: 14, isCard: true)
  }
  private func install(
    stack: NativeStack, radius: CGFloat, atBottom: Bool = false, isCard: Bool = false
  ) {
    let backdrop = NativeBlurSurface(style: .popover, cornerRadius: radius, content: stack)
    let cardID = isCard ? "terminal-status-card" : nil
    #if os(macOS)
      backdrop.configureAccessibility(id: cardID, role: .group, isElement: true)
    #else
      backdrop.identify(cardID)
    #endif
    self.atBottom = atBottom
    self.isCard = isCard
    panel = backdrop
    addSubview(backdrop)
    requestLayout()
  }
  private func makeRetryButton(_ title: String, id: String? = nil, prominent: Bool) -> NativeButton
  {
    let button = makeTerminalActionButton(title, id: id, prominent: prominent)
    button.isEnabled = isRetryEnabled
    button.onPress = { [weak self, weak button] in
      if let self, self.isRetryEnabled, button === self.retryButton { self.retryAction?() }
    }
    retryButton = button
    return button
  }
}

final class TerminalFindBar: NativeBlurSurface {
  private static func iconButton(_ title: LocalizedStringResource, _ symbol: String) -> NativeButton
  { NativeButton(String(localized: title), symbol: symbol, iconOnly: true) }
  private let field = NativeSearchField(
    String(localized: "Find"), label: String(localized: "Find in terminal"))
  private let count = NativeLabel(
    font: .monospacedDigit(size: NativeFont.preferredFont(forTextStyle: .caption1).pointSize),
    secondary: true, lines: 1)
  private let previous = iconButton("Previous match", "chevron.up")
  private let next = iconButton("Next match", "chevron.down")
  private let close = iconButton("Close find", "xmark")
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
    controls.applyLayoutDirection(isLayoutRightToLeft ? .rightToLeft : .leftToRight)
    self.controller = controller
    field.value = controller.search?.needle ?? ""
    let label = controller.search?.matchText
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
      let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
      guard event.type == .keyDown, mods == .command || mods == [.command, .shift],
        event.charactersIgnoringModifiers?.lowercased() == "g", field.isEnabled,
        let responder = unsafe window?.firstResponder as? NSView,
        responder === field.searchField.currentEditor() || responder.isDescendant(of: self),
        !field.hasMarkedText
      else { return super.performKeyEquivalent(with: event) }
      controller?.searchNext(backwards: mods.contains(.shift))
      return true
    }
    override func cancelOperation(_ sender: Any?) { closeFind() }
  #else
    var isEditing: Bool { field.searchField.isFirstResponder }
    func focusField() { field.focus() }
    func resignSearchFocus() { field.searchField.resignFirstResponder() }
    override var keyCommands: [UIKeyCommand] {
      [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(escKey))]
    }
    @objc private func escKey() { closeFind() }
  #endif
}
