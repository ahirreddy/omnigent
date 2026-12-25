#if os(iOS)
  import OmnigentBrowser
  import OmnigentCoreFFI
  import OmnigentPlatform
  import UIKit

  final class RemoteBrowserTouchLayout {
    private let store: RemoteBrowserStore
    private let showSessions: (@MainActor () -> Void)?
    private let tabsButton: UIView?
    private let bar = UIView()
    private let pill: RemoteAddressPill
    private let collapsed = UIButton()
    private let cancel = UIButton(configuration: .glass())
    private let toolbar = RemoteGlass()
    private let buttons: RemoteTouchButtons
    private let handoff = RemoteTouchBanner()
    private let notice = RemoteTouchBanner()
    private let observation = NativeObservation()
    private let menuObservation = NativeObservation()
    private let scrollObservation = NativeObservation()
    private var collapse = RemoteChromeCollapse()
    private var state: State?
    private var sizeClass = UIUserInterfaceSizeClass.unspecified
    private weak var page: RemoteBrowserPage?
    var presenter: UIViewController? {
      get { buttons.presenter }
      set { buttons.presenter = newValue }
    }
    private struct State: Equatable {
      let url: String
      let color: RemoteEdgeColor?
      let keyboard: Bool
      let notice: String?
      let status: RemoteControlStatus
      init(store: RemoteBrowserStore) {
        (url, color, keyboard, notice, status) = (store.navigation.url, store.edgeColor, store.canSendInput && store.snapshot.textInput.mode != .none, store.notice, store.controlStatus)
      }
    }
    init(store: RemoteBrowserStore, showSessions: (@MainActor () -> Void)?, tabsButton: UIView?) {
      (self.store, self.showSessions, self.tabsButton, pill, buttons) = (store, showSessions, tabsButton, RemoteAddressPill(store: store), RemoteTouchButtons(store: store))
    }
    func attach(presenter: UIViewController) { self.presenter = presenter }
    func install(in page: RemoteBrowserPage) {
      self.page = page
      page.identify("remote-browser.tab")
      (buttons.toggleKeyboard, page.backgroundColor, bar.accessibilityIdentifier) = ({ [weak page] in page?.surface.toggleChromeKeyboard() }, .systemBackground, "remote-browser.addressBar")
      (collapsed.accessibilityIdentifier, collapsed.accessibilityHint) = ("remote-browser.addressBar.collapsed", "Shows the address bar and toolbar")
      collapsed.onPress { [weak self] in
        self?.collapse.expand()
        self?.transition()
      }
      (pill.editingChanged, cancel.accessibilityIdentifier) = ({ [weak self] in self?.transition() }, "remote-browser.address.cancel")
      cancel.configuration?.title = "Cancel"
      cancel.onPress { [weak pill] in pill?.cancelEditing() }
      (toolbar.accessibilityIdentifier, handoff.accessibilityIdentifier, notice.accessibilityIdentifier) = ("remote-browser.toolbar", "remote-browser.handoff", "remote-browser.notice")
      page.addSubviews([bar, collapsed, notice, handoff, toolbar])
      bar.addSubviews([pill, cancel])
      if let tabsButton { toolbar.contentView.addSubview(tabsButton) }
      observation.bind { [store] in State(store: store) } update: { [weak self] in self?.update($0) }
      menuObservation.bind { [store] in RemotePageMenu.State(store: store) } update: { [weak self] _ in self?.updateMenu() }
      scrollObservation.bind { [store] in store.snapshot.scroll } update: { [weak self] metrics in
        if let self, let metrics, store.canSendInput, collapse.scrolled(metrics) { transition() }
      }
    }
    private func updateMenu() {
      guard sizeClass != .unspecified else { return }
      pill.menu.menu = RemotePageMenu(
        store: store, showSessions: sizeClass == .compact ? showSessions : nil,
        editCustomSize: { [weak self] in if let self, let page { store.presentCustomSize(from: page, height: 260) } },
        showVideoSettings: { [weak self] in self?.presentVideoSettings() }).makeMenu()
    }
    private func presentVideoSettings() {
      let (settings, sheet) = (RemoteStreamSettingsView(store: store), UIViewController())
      (settings.done, sheet.view) = ({ [weak sheet] in sheet?.dismiss(animated: true) }, settings)
      sheet.sheetPresentationController?.detents = [.medium(), .large()]
      presenter?.present(sheet, animated: true)
    }
    private func update(_ next: State) {
      if state?.color != next.color {
        page?.backgroundColor = next.color.map { UIColor(red: $0.red, green: $0.green, blue: $0.blue, alpha: 1) } ?? .systemBackground
        let style = next.color.map { $0.isDark ? UIUserInterfaceStyle.dark : .light } ?? .unspecified
        (bar.overrideUserInterfaceStyle, collapsed.overrideUserInterfaceStyle) = (style, style)
      }
      var animate = state?.keyboard != next.keyboard && state != nil
      if state?.url != next.url {
        let address = RemoteAddressDisplay(url: next.url)
        (collapsed.configuration, collapsed.accessibilityValue) = (address.buttonConfiguration(collapsed: true), address.isSecure ? "Secure" : nil)
        if collapse.expand() { animate = true }
      }
      if state?.status != next.status { handoff.setHandoff(next.status, store: store) }
      if state == nil || state?.notice != next.notice { notice.setNotice(next.notice) }
      state = next
      page?.setNeedsLayout()
      if animate { transition() }
    }
    private func transition() {
      guard let page else { return }
      page.setNeedsLayout()
      UIView.animate(withDuration: unsafe UIAccessibility.isReduceMotionEnabled ? 0.2 : 0.35, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState, .curveEaseInOut]) { page.layoutIfNeeded() }
    }
    func layout(in page: RemoteBrowserPage) {
      let compact = page.traitCollection.horizontalSizeClass == .compact
      if exchange(&sizeClass, page.traitCollection.horizontalSizeClass) != page.traitCollection.horizontalSizeClass {
        buttons.install(in: compact ? toolbar.contentView : bar, glass: !compact)
        updateMenu()
      }
      let (safe, folded, keyboardTop) = (page.bounds.inset(by: page.safeAreaInsets), compact && collapse.isCollapsed && !pill.editing, page.keyboardLayoutGuide.layoutFrame.minY)
      let top = safe.minY + (folded ? 32 : 60)
      let typing = store.isChrome && keyboardTop > 0 && keyboardTop < safe.maxY
      let visible = compact && !folded && !pill.editing && state?.keyboard != true && !typing
      let lowerEdge = store.isChrome ? (typing ? keyboardTop : safe.maxY - (visible ? 62 : 0)) : page.bounds.height
      let rect = CGRect(x: 0, y: top, width: page.bounds.width, height: max(0, lowerEdge - top))
      if page.surface.frame != rect { page.surface.frame = rect }
      (page.status.frame, collapsed.frame) = (rect, CGRect(x: safe.minX, y: safe.minY, width: safe.width, height: 32))
      show(collapsed, when: folded)
      show(bar, when: !folded)
      layoutBar(safe, compact: compact)
      let bottom = typing ? keyboardTop : safe.maxY - (page.safeAreaInsets.bottom > 0 ? 0 : 8)
      layoutToolbar(safe, bottom: bottom, visible: visible)
      layoutBanners(safe, top: top, bottom: bottom - (visible ? 58 : 0), compact: compact)
    }
    private func layoutBanners(_ safe: CGRect, top: CGFloat, bottom: CGFloat, compact: Bool) {
      var floorY = bottom
      if !handoff.isHidden {
        let size = handoff.sizeThatFits(CGSize(width: min(560, max(0, safe.width - 32)), height: 96))
        handoff.frame = CGRect(origin: CGPoint(x: safe.midX - size.width / 2, y: compact ? floorY - size.height : top + 8), size: size)
        if compact { floorY -= size.height + 8 }
      }
      if !notice.isHidden {
        let size = notice.sizeThatFits(CGSize(width: max(0, safe.width - 24), height: 100))
        notice.frame = CGRect(x: safe.midX - size.width / 2, y: floorY - size.height, width: size.width, height: size.height)
      }
    }
    private func show(_ view: UIView, when visible: Bool) {
      let target: CGFloat = visible ? 1 : 0
      guard view.alpha != target else { return }
      let duration = UIView.inheritedAnimationDuration
      guard duration > 0 else {
        (view.alpha, view.isHidden) = (target, !visible)
        return
      }
      if visible { view.isHidden = false }
      UIView.animate(withDuration: duration, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) { view.alpha = target } completion: { _ in view.isHidden = view.alpha == 0 }
    }
    private func layoutBar(_ safe: CGRect, compact: Bool) {
      let (editing, inset): (Bool, CGFloat) = (pill.editing, compact ? 16 : 20)
      let (extra, side): (CGFloat, CGFloat) = (editing ? ceil(cancel.sizeThatFits(safe.size).width) + 8 : 0, !compact && !editing ? 104 : 0)
      let width = min(720, max(0, safe.width - 2 * (inset + side) - extra))
      let (total, rtl) = (width + 2 * side + extra, bar.effectiveUserInterfaceLayoutDirection == .rightToLeft)
      (bar.frame, pill.frame, cancel.frame) = (CGRect(x: safe.midX - total / 2, y: safe.minY + 4, width: total, height: 48), CGRect(x: side + (rtl ? extra : 0), y: 0, width: width, height: 48), CGRect(x: rtl ? 0 : width + 8, y: 2, width: max(0, extra - 8), height: 44))
      show(cancel, when: editing)
      guard !compact else { return }
      for (idx, btn) in buttons.buttons.enumerated() {
        let pos = rtl ? 3 - idx : idx
        btn.frame = CGRect(x: CGFloat(pos) * 52 + (pos < 2 ? 0 : width + 8), y: 2, width: 44, height: 44)
        show(btn, when: !editing)
      }
    }
    private func layoutToolbar(_ safe: CGRect, bottom: CGFloat, visible: Bool) {
      show(toolbar, when: visible)
      guard sizeClass == .compact else { return }
      let offset: CGFloat = unsafe visible || UIAccessibility.isReduceMotionEnabled ? 0 : 62
      toolbar.frame = CGRect(x: safe.minX + 24, y: bottom - 50 + offset, width: max(0, safe.width - 48), height: 50)
      var controls: [UIView] = buttons.buttons + (tabsButton.map { [$0] } ?? [])
      if toolbar.effectiveUserInterfaceLayoutDirection == .rightToLeft { controls.reverse() }
      let width = max(0, toolbar.bounds.width - 12) / CGFloat(controls.count)
      for (idx, view) in controls.enumerated() {
        view.frame = CGRect(x: 6 + CGFloat(idx) * width, y: 0, width: width, height: 50)
        show(view, when: true)
      }
    }
  }
  final class RemoteTouchBanner: UIView {
    private let glass = RemoteGlass(interactive: false)
    private let stack = UIStackView()
    private let icon = UIImageView()
    private let label = UILabel()
    private let take = UIButton(configuration: .prominentGlass())
    private let dismiss = UIButton()
    private var reason: String?
    private var dismissed: String?
    private weak var store: RemoteBrowserStore?
    init() {
      super.init(frame: .zero)
      addSubview(glass)
      (stack.alignment, stack.spacing, stack.isLayoutMarginsRelativeArrangement, stack.directionalLayoutMargins) = (.center, 10, true, .init(top: 6, leading: 14, bottom: 6, trailing: 12))
      for child in [icon, label, take, dismiss] as [UIView] { stack.addArrangedSubview(child) }
      glass.contentView.addSubview(stack)
      (label.font, label.adjustsFontForContentSizeCategory) = (.preferredFont(forTextStyle: .callout), true)
      label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      (take.tintColor, take.accessibilityIdentifier) = (.systemPink, "remote-browser.handoff.takeOver")
      take.configuration?.title = "Take Over"
      take.onPress { [weak self] in self?.store?.takeControl() }
      dismiss.remoteButton("Dismiss", icon: "xmark", id: "handoff.dismiss")
      dismiss.configuration?.baseForegroundColor = .secondaryLabel
      let width = dismiss.widthAnchor.constraint(equalToConstant: 36)
      (width.priority, width.isActive, dismiss.heightAnchor.constraint(equalToConstant: 36).isActive) = (.defaultHigh, true, true)
      dismiss.onPress { [weak self] in
        guard let self else { return }
        (dismissed, isHidden) = (reason, true)
        superview?.setNeedsLayout()
      }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    override func sizeThatFits(_ size: CGSize) -> CGSize {
      let width = min(size.width, stack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width)
      let fit = stack.systemLayoutSizeFitting(CGSize(width: width, height: size.height), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
      return CGSize(width: width, height: min(size.height, ceil(fit.height)))
    }
    override func layoutSubviews() {
      super.layoutSubviews()
      (glass.frame, stack.frame) = (bounds, bounds)
    }
    func setNotice(_ message: String?) {
      (isHidden, label.text, label.numberOfLines, icon.image, icon.tintColor, take.isHidden, dismiss.isHidden) = (message == nil, message, 0, UIImage(systemName: "exclamationmark.bubble"), .label, true, true)
    }
    func setHandoff(_ status: RemoteControlStatus, store: RemoteBrowserStore) {
      guard case .agentNeedsYou(let reason) = status.kind, reason != dismissed else {
        isHidden = true
        return
      }
      (self.reason, self.store, label.text, label.numberOfLines, icon.image, icon.tintColor, take.isHidden, isHidden) = (reason, store, status.message, 2, UIImage(systemName: "hand.raised.fill"), .systemPink, !status.canTakeOver, false)
    }
  }
  final class RemoteGlass: UIVisualEffectView {
    init(interactive: Bool = true) {
      let glass = UIGlassEffect(style: .regular)
      glass.isInteractive = interactive
      super.init(effect: glass)
      cornerConfiguration = .capsule()
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
  }
  extension UIButton {
    func onPress(_ action: @escaping @MainActor () -> Void) { addAction(UIAction { _ in action() }, for: .primaryActionTriggered) }
    func remoteButton(_ title: String, icon: String, id: String, glass: Bool = false) {
      var style = glass ? Configuration.glass() : .plain()
      (style.contentInsets, style.image, style.preferredSymbolConfigurationForImage, style.baseForegroundColor, style.cornerStyle) = (.zero, UIImage(systemName: icon), .init(textStyle: .title3), .label, .capsule)
      (configuration, accessibilityLabel, accessibilityIdentifier) = (style, title, "remote-browser.\(id)")
    }
  }
  final class RemoteAddressPill: UIView, UITextFieldDelegate {
    let menu = UIButton()
    var editingChanged: (() -> Void)?
    private(set) var editing = false
    private let store: RemoteBrowserStore
    private let glass = RemoteGlass()
    private let domain = UIButton()
    private let reload = UIButton()
    private let field = UITextField()
    private let clear = UIButton()
    private let search = UIImageView(image: UIImage(systemName: "magnifyingglass"))
    private let progress = BrowserLoadingProgress(identifier: "remote-browser.progress")
    private let observation = NativeObservation()
    private struct State: Equatable {
      let url: String
      let loading: Bool
      let progress: Double
      let ended: Bool
    }
    init(store: RemoteBrowserStore) {
      self.store = store
      super.init(frame: .zero)
      addSubviews([glass, progress])
      glass.contentView.addSubviews([menu, domain, reload, field, clear, search])
      menu.remoteButton("Page Menu", icon: "list.bullet.below.rectangle", id: "menu")
      (menu.showsMenuAsPrimaryAction, domain.accessibilityHint, domain.accessibilityIdentifier) = (true, "Edits the address", "remote-browser.address")
      domain.onPress { [weak self] in self?.beginEditing() }
      reload.onPress { [store] in store.navigate(store.loadAction) }
      (search.contentMode, search.tintColor, search.isAccessibilityElement) = (.center, .secondaryLabel, false)
      (field.accessibilityIdentifier, field.placeholder, field.autocapitalizationType, field.autocorrectionType, field.keyboardType, field.returnKeyType, field.font, field.adjustsFontForContentSizeCategory, field.delegate) = (
        "remote-browser.address", "Search or enter website", .none, .no, .webSearch, .go, .preferredFont(forTextStyle: .body), true, self)
      field.addTarget(self, action: #selector(updateClear), for: .editingChanged)
      clear.remoteButton("Clear", icon: "xmark.circle.fill", id: "address.clear")
      clear.configuration?.baseForegroundColor = .secondaryLabel
      clear.onPress { [weak self] in
        self?.field.text = ""
        self?.updateClear()
      }
      showControls()
      observation.bind {
        let nav = store.navigation
        return State(url: nav.url, loading: nav.loading, progress: nav.progress, ended: store.navigationDisabled)
      } update: { [weak self] in self?.update($0) }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    override func layoutSubviews() {
      super.layoutSubviews()
      let (start, end, rtl) = (CGRect(x: 0, y: 2, width: 44, height: 44), CGRect(x: bounds.width - 44, y: 2, width: 44, height: 44), effectiveUserInterfaceLayoutDirection == .rightToLeft)
      let extra: CGFloat = clear.isHidden ? 36 : 0
      (glass.frame, menu.frame, search.frame, reload.frame, clear.frame, domain.frame, field.frame, progress.frame) = (
        bounds, rtl ? end : start, rtl ? end : start, rtl ? start : end, rtl ? start : end,
        CGRect(x: 46, y: 2, width: max(0, bounds.width - 92), height: 44),
        CGRect(x: rtl ? 44 - extra : 44, y: 2, width: max(0, bounds.width - 88 + extra), height: 44),
        CGRect(x: 20, y: bounds.height - 2.5, width: max(0, bounds.width - 40), height: 2.5))
    }
    private func update(_ state: State) {
      let address = RemoteAddressDisplay(url: state.url)
      (domain.configuration, domain.accessibilityLabel, domain.accessibilityValue, domain.isEnabled) = (address.buttonConfiguration(), address.isEmpty ? "Search or enter website" : "Address, \(address.domain)", address.isSecure ? "Secure" : nil, !state.ended)
      if state.loading && !store.isChrome { reload.remoteButton("Stop", icon: "xmark", id: "stop") } else { reload.remoteButton("Reload", icon: "arrow.clockwise", id: "reload") }
      reload.isEnabled = !state.ended
      progress.update(loading: state.loading, progress: state.progress)
    }
    private func beginEditing() {
      (field.text, editing) = (store.navigation.url == "about:blank" ? "" : store.navigation.url, true)
      showControls()
      editingChanged?()
      field.becomeFirstResponder()
      field.selectAll(nil)
    }
    @objc private func updateClear() {
      clear.isHidden = !editing || field.text?.isEmpty != false
      setNeedsLayout()
    }
    private func showControls() {
      for view in [menu, domain, reload] { view.isHidden = editing }
      (field.isHidden, search.isHidden) = (!editing, !editing)
      updateClear()
    }
    func cancelEditing() {
      guard exchange(&editing, false) else { return }
      field.resignFirstResponder()
      showControls()
      editingChanged?()
    }
    func textFieldDidEndEditing(_ textField: UITextField) { cancelEditing() }
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
      if store.submitAddress(textField.text ?? "") { cancelEditing() }
      return false
    }
  }
  final class RemoteTouchButtons {
    private let store: RemoteBrowserStore
    private let back = UIButton()
    private let forward = UIButton()
    private let share = UIButton()
    private let control = UIButton()
    private let observation = NativeObservation()
    private var glass = false
    var toggleKeyboard: (() -> Void)?
    weak var presenter: UIViewController?
    var buttons: [UIButton] { [back, forward, share, control] }
    private struct State: Equatable {
      let back: Bool
      let forward: Bool
      let link: URL?
      let status: RemoteControlStatus
      init(store: RemoteBrowserStore) {
        let nav = store.navigation
        (back, forward, link, status) = (nav.canGoBack && !store.navigationDisabled, nav.canGoForward && !store.navigationDisabled, RemoteAddressDisplay(url: nav.url).isEmpty ? nil : URL(string: nav.url), store.controlStatus)
      }
    }
    init(store: RemoteBrowserStore) {
      self.store = store
      back.onPress { store.navigate(.back) }
      forward.onPress { store.navigate(.forward) }
      control.onPress { [weak self] in if store.isChrome { self?.toggleKeyboard?() } else { store.toggleControl() } }
      share.onPress { [weak self] in self?.shareLink() }
      observation.bind { State(store: store) } update: { [weak self] in self?.update($0) }
    }
    private func shareLink() {
      guard let url = State(store: store).link else { return }
      let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
      if let pop = sheet.popoverPresentationController { (pop.sourceView, pop.sourceRect) = (share, share.bounds) }
      presenter?.present(sheet, animated: true)
    }
    func install(in parent: UIView, glass: Bool) {
      guard back.superview !== parent else { return }
      self.glass = glass
      parent.addSubviews(buttons)
      back.remoteButton("Back", icon: "chevron.backward", id: "back", glass: glass)
      forward.remoteButton("Forward", icon: "chevron.forward", id: "forward", glass: glass)
      share.remoteButton("Share", icon: "square.and.arrow.up", id: "share", glass: glass)
      update(State(store: store))
    }
    private func update(_ state: State) {
      (back.isEnabled, forward.isEnabled, share.isEnabled) = (state.back, state.forward, state.link != nil)
      if store.isChrome {
        control.remoteButton("Toggle Keyboard", icon: "keyboard", id: "keyboardToggle", glass: glass)
        control.isEnabled = store.canSendInput
        return
      }
      let status = state.status
      if status.kind == .inControl {
        control.remoteButton("Hand Back to Agent", icon: "hand.point.up.left.fill", id: "handBack", glass: glass)
        if var cfg = control.configuration {
          (cfg.baseForegroundColor, cfg.background.backgroundColor, cfg.background.backgroundInsets) = (.tintColor, .tintColor.withAlphaComponent(0.18), .init(top: 5, leading: 0, bottom: 5, trailing: 0))
          control.configuration = cfg
        }
      } else if status.canTakeOver {
        control.remoteButton("Take Over", icon: status.needsYou ? "hand.raised.fill" : "hand.point.up.left", id: "takeOver", glass: glass)
        if status.needsYou { control.configuration?.baseForegroundColor = .systemPink }
      } else { control.remoteButton(status.message, icon: status.kind == .viewing ? "eye" : "hand.point.up.left", id: "control", glass: glass) }
      (control.accessibilityValue, control.isEnabled) = (status.message, status.canTakeOver || status.kind == .inControl)
    }
  }
  struct RemotePageMenu {
    let store: RemoteBrowserStore
    let showSessions: (@MainActor () -> Void)?
    let editCustomSize: @MainActor () -> Void
    let showVideoSettings: @MainActor () -> Void
    struct State: Equatable {
      let status: RemoteControlStatus
      let hasLink: Bool
      let zoom: Int?
      let mode: RemoteViewportMode
      let canControl: Bool
      let profile: String
      let chrome: ChromeBrowserState?
      init(store: RemoteBrowserStore) {
        (status, hasLink, zoom, mode, canControl, profile, chrome) = (
          store.controlStatus, !RemoteAddressDisplay(url: store.navigation.url).isEmpty, store.zoomPercent,
          store.viewportMode, store.canSendInput, store.profile, store.snapshot.chrome)
      }
    }
    func makeMenu() -> UIMenu {
      let state = State(store: store)
      var groups: [UIMenuElement] = showSessions.map { [action("Sessions", icon: "sidebar.leading", id: "menu.sessions", perform: $0)] } ?? []
      if store.isChrome {
        if let chrome = state.chrome { groups.append(chromeMenu(chrome, enabled: state.canControl)) }
      } else { groups.append(control(state.status)) }
      let links = [action("Copy Link", icon: "link", id: "copyLink", enabled: state.hasLink) { [store] in store.pasteboard.write(store.navigation.url) }]
        + (state.zoom.map { [action("Reset Zoom (\($0)%)", icon: "arrow.down.right.and.arrow.up.left", id: "resetZoom") { [store] in store.resetZoom() }] } ?? [])
      groups.append(UIMenu(options: .displayInline, children: links))
      if store.isChrome {
        if state.canControl { groups.append(action("Paste in Page", icon: "doc.on.clipboard", id: "chrome.paste") { [store] in store.paste() }) }
        return UIMenu(children: groups)
      }
      let (viewportMenu, site) = (UIMenu(title: "Viewport: \(state.mode.title)", image: UIImage(systemName: "aspectratio"), identifier: .init("remote-browser.viewport"), children: store.viewportMenuItems(includeMobile: true, editCustomSize: editCustomSize).map(Self.uiElement)), state.mode.requestsMobileSite)
      groups += [
        UIMenu(options: .displayInline, children: [
          viewportMenu,
          action(site ? "Request Desktop Website" : "Request Mobile Website", icon: site ? "desktopcomputer" : "iphone", id: "viewport.mobileSite", enabled: state.mode.isMobile) { [store] in store.requestMobileWebsite(!site) },
          action("Video Settings", icon: "slider.horizontal.3", id: "video", perform: showVideoSettings),
        ]),
        UIMenu(options: .displayInline, children: [action("Profile: \(state.profile)", icon: "server.rack", id: "profile", enabled: false) {}]),
      ]
      return UIMenu(children: groups)
    }
    private func chromeMenu(_ chrome: ChromeBrowserState, enabled: Bool) -> UIMenu {
      UIMenu(title: "Chrome Tabs", options: .displayInline, children: ChromePageCommand.menu(chrome).enumerated().map { idx, cmd in
        let item = action(cmd.title, icon: cmd.symbol, id: "chrome.\(idx)", enabled: enabled) { [store] in store.chromeTab(cmd.action) }
        if cmd.selected { item.state = .on }
        if case .close = cmd.action { item.attributes.insert(.destructive) }
        return item
      })
    }
    private func control(_ status: RemoteControlStatus) -> UIMenuElement {
      let button: UIAction
      if status.kind == .inControl { button = action("Hand Back to Agent", icon: "hand.point.up.left.fill", id: "menu.handBack") { [store] in store.releaseControl() } }
      else if status.canTakeOver { button = action("Take Over", icon: "hand.point.up.left", id: "menu.takeOver") { [store] in store.takeControl() } }
      else { return action(status.message, icon: "eye", id: "menu.control", enabled: false) {} }
      return UIMenu(title: status.message, options: .displayInline, children: [button])
    }
    private static func uiElement(_ entry: NativeMenuItem) -> UIMenuElement {
      let image = entry.symbol.flatMap { UIImage(systemName: $0) }
      if !entry.children.isEmpty { return UIMenu(title: entry.title, image: image, identifier: entry.identifier.map(UIMenu.Identifier.init), children: entry.children.map(uiElement)) }
      let item = UIAction(title: entry.title, image: image, identifier: entry.identifier.map(UIAction.Identifier.init), attributes: entry.isEnabled ? [] : .disabled, state: entry.isSelected ? .on : .off) { _ in entry.perform() }
      item.accessibilityIdentifier = entry.identifier
      return item
    }
    private func action(_ title: String, icon: String? = nil, id: String, enabled: Bool = true, perform: @escaping @MainActor () -> Void) -> UIAction {
      let identifier = "remote-browser.\(id)"
      let item = UIAction(title: title, image: icon.flatMap { UIImage(systemName: $0) }, identifier: UIAction.Identifier(identifier), attributes: enabled ? [] : .disabled) { _ in perform() }
      item.accessibilityIdentifier = identifier
      return item
    }
  }
#endif
