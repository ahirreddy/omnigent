#if os(iOS)
  import OmnigentBrowser
  import OmnigentCoreFFI
  import OmnigentPlatform
  import UIKit

  /// The phone splits its controls between a floating address pill and a bottom toolbar.
  /// Regular-width tabs put all the controls on one row above the page.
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
        url = store.navigation.url
        color = store.edgeColor
        keyboard = store.canSendInput && store.snapshot.textInput.mode != .none
        notice = store.notice
        status = store.controlStatus
      }
    }

    init(store: RemoteBrowserStore, showSessions: (@MainActor () -> Void)?, tabsButton: UIView?) {
      self.store = store
      self.showSessions = showSessions
      self.tabsButton = tabsButton
      pill = RemoteAddressPill(store: store)
      buttons = RemoteTouchButtons(store: store)
    }

    func install(in page: RemoteBrowserPage) {
      self.page = page
      buttons.toggleKeyboard = { [weak page] in page?.surface.toggleChromeKeyboard() }
      page.backgroundColor = .systemBackground
      bar.accessibilityIdentifier = "remote-browser.addressBar"
      collapsed.accessibilityIdentifier = "remote-browser.addressBar.collapsed"
      collapsed.accessibilityHint = "Shows the address bar and toolbar"
      collapsed.addAction(
        UIAction { [weak self] _ in
          self?.collapse.expand()
          self?.transition()
        }, for: .primaryActionTriggered)
      pill.editingChanged = { [weak self] in self?.transition() }
      cancel.configuration?.title = "Cancel"
      cancel.accessibilityIdentifier = "remote-browser.address.cancel"
      cancel.addTarget(
        pill, action: #selector(RemoteAddressPill.cancelEditing), for: .primaryActionTriggered)
      toolbar.accessibilityIdentifier = "remote-browser.toolbar"
      handoff.accessibilityIdentifier = "remote-browser.handoff"
      notice.accessibilityIdentifier = "remote-browser.notice"
      for view in [bar, collapsed, notice, handoff, toolbar] as [UIView] { page.addSubview(view) }
      bar.addSubview(pill)
      bar.addSubview(cancel)
      if let tabsButton { toolbar.contentView.addSubview(tabsButton) }
      observe()
    }

    private func observe() {
      observation.bind { [store] in
        State(store: store)
      } update: { [weak self] in
        self?.update($0)
      }
      menuObservation.bind { [store] in
        RemotePageMenu.State(store: store)
      } update: { [weak self] _ in
        self?.updateMenu()
      }
      scrollObservation.bind { [store] in
        store.snapshot.scroll
      } update: { [weak self] metrics in
        // A scroll from the agent must not take the controls out from under the user.
        guard let self, let metrics, store.canSendInput, collapse.scrolled(metrics) else { return }
        transition()
      }
    }

    private func updateMenu() {
      guard sizeClass != .unspecified else { return }
      pill.menu.menu = RemotePageMenu(
        store: store, showSessions: sizeClass == .compact ? showSessions : nil,
        editCustomSize: { [weak self] in self?.presentCustomSize() },
        showVideoSettings: { [weak self] in self?.presentVideoSettings() }
      ).makeMenu()
    }

    private func presentCustomSize() {
      let form = RemoteCustomSizeSheet(initial: store.customSizeInitial) { [store] in
        store.viewportMode = .fixed($0)
      }
      presenter?.present(UINavigationController(rootViewController: form), animated: true)
    }

    private func presentVideoSettings() {
      let settings = RemoteStreamSettingsView(store: store)
      let sheet = UIViewController()
      settings.done = { [weak sheet] in sheet?.dismiss(animated: true) }
      sheet.view = settings
      sheet.sheetPresentationController?.detents = [.medium(), .large()]
      presenter?.present(sheet, animated: true)
    }

    private func update(_ next: State) {
      if state?.color != next.color {
        let color = next.color
        page?.backgroundColor =
          color.map { UIColor(red: $0.red, green: $0.green, blue: $0.blue, alpha: 1) }
          ?? .systemBackground
        let style = color.map { $0.isDark ? UIUserInterfaceStyle.dark : .light } ?? .unspecified
        bar.overrideUserInterfaceStyle = style
        collapsed.overrideUserInterfaceStyle = style
      }
      var animate = state?.keyboard != next.keyboard && state != nil
      if state?.url != next.url {
        let address = RemoteAddressDisplay(url: next.url)
        collapsed.configuration = address.buttonConfiguration(collapsed: true)
        collapsed.accessibilityValue = address.isSecure ? "Secure" : nil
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
      let reduced = unsafe UIAccessibility.isReduceMotionEnabled
      UIView.animate(
        withDuration: reduced ? 0.2 : 0.35, delay: 0,
        options: [.allowUserInteraction, .beginFromCurrentState, .curveEaseInOut]
      ) {
        page.layoutIfNeeded()
      }
    }

    func layout(in page: RemoteBrowserPage) {
      let compact = page.traitCollection.horizontalSizeClass == .compact
      if sizeClass != page.traitCollection.horizontalSizeClass {
        sizeClass = page.traitCollection.horizontalSizeClass
        buttons.install(in: compact ? toolbar.contentView : bar, glass: !compact)
        updateMenu()
      }
      let safe = page.bounds.inset(by: page.safeAreaInsets)
      let folded = compact && collapse.isCollapsed && !pill.editing
      let top = safe.minY + (folded ? 32 : 60)
      let keyboardTop = page.keyboardLayoutGuide.layoutFrame.minY
      let typing = store.isChrome && keyboardTop > 0 && keyboardTop < safe.maxY
      let visible = compact && !folded && !pill.editing && state?.keyboard != true && !typing
      let lowerEdge: CGFloat
      if store.isChrome {
        lowerEdge = typing ? keyboardTop : safe.maxY - (visible ? 62 : 0)
      } else {
        lowerEdge = page.bounds.height
      }
      let rect = CGRect(
        x: 0, y: top, width: page.bounds.width, height: max(0, lowerEdge - top))
      if page.surface.frame != rect { page.surface.frame = rect }
      page.status.frame = rect
      collapsed.frame = CGRect(x: safe.minX, y: safe.minY, width: safe.width, height: 32)
      show(collapsed, when: folded)
      show(bar, when: !folded)
      layoutBar(safe, compact: compact)
      var bottom = typing ? keyboardTop : safe.maxY - (page.safeAreaInsets.bottom > 0 ? 0 : 8)
      layoutToolbar(safe, bottom: bottom, visible: visible)
      if visible { bottom -= 58 }
      if !handoff.isHidden {
        let size = handoff.sizeThatFits(
          CGSize(width: min(560, max(0, safe.width - 32)), height: 96))
        let origin = CGPoint(
          x: safe.midX - size.width / 2, y: compact ? bottom - size.height : top + 8)
        handoff.frame = CGRect(origin: origin, size: size)
        if compact { bottom -= size.height + 8 }
      }
      if !notice.isHidden {
        let size = notice.sizeThatFits(CGSize(width: max(0, safe.width - 24), height: 100))
        notice.frame = CGRect(
          x: safe.midX - size.width / 2, y: bottom - size.height, width: size.width,
          height: size.height)
      }
    }

    private func show(_ view: UIView, when visible: Bool) {
      let target: CGFloat = visible ? 1 : 0
      guard view.alpha != target else { return }
      let duration = UIView.inheritedAnimationDuration
      guard duration > 0 else {
        view.alpha = target
        view.isHidden = !visible
        return
      }
      if visible { view.isHidden = false }
      UIView.animate(
        withDuration: duration, delay: 0,
        options: [.allowUserInteraction, .beginFromCurrentState]
      ) {
        view.alpha = target
      } completion: { _ in
        view.isHidden = view.alpha == 0
      }
    }

    private func layoutBar(_ safe: CGRect, compact: Bool) {
      let editing = pill.editing
      let inset: CGFloat = compact ? 16 : 20
      let extra: CGFloat = editing ? ceil(cancel.sizeThatFits(safe.size).width) + 8 : 0
      let side: CGFloat = !compact && !editing ? 104 : 0
      let width = min(720, max(0, safe.width - 2 * (inset + side) - extra))
      let total = width + 2 * side + extra
      bar.frame = CGRect(x: safe.midX - total / 2, y: safe.minY + 4, width: total, height: 48)
      let rtl = bar.effectiveUserInterfaceLayoutDirection == .rightToLeft
      pill.frame = CGRect(x: side + (rtl ? extra : 0), y: 0, width: width, height: 48)
      show(cancel, when: editing)
      cancel.frame = CGRect(x: rtl ? 0 : width + 8, y: 2, width: max(0, extra - 8), height: 44)
      guard !compact else { return }
      for (index, button) in buttons.buttons.enumerated() {
        let position = rtl ? 3 - index : index
        let offset = CGFloat(position) * 52 + (position < 2 ? 0 : width + 8)
        button.frame = CGRect(x: offset, y: 2, width: 44, height: 44)
        show(button, when: !editing)
      }
    }

    private func layoutToolbar(_ safe: CGRect, bottom: CGFloat, visible: Bool) {
      show(toolbar, when: visible)
      guard sizeClass == .compact else { return }
      let offset: CGFloat = unsafe visible || UIAccessibility.isReduceMotionEnabled ? 0 : 62
      toolbar.frame = CGRect(
        x: safe.minX + 24, y: bottom - 50 + offset, width: max(0, safe.width - 48), height: 50)
      var controls: [UIView] = buttons.buttons
      if let tabsButton { controls.append(tabsButton) }
      if toolbar.effectiveUserInterfaceLayoutDirection == .rightToLeft { controls.reverse() }
      let width = max(0, toolbar.bounds.width - 12) / CGFloat(controls.count)
      for (index, view) in controls.enumerated() {
        view.frame = CGRect(x: 6 + CGFloat(index) * width, y: 0, width: width, height: 50)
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
      stack.alignment = .center
      stack.spacing = 10
      stack.isLayoutMarginsRelativeArrangement = true
      stack.directionalLayoutMargins = .init(top: 6, leading: 14, bottom: 6, trailing: 12)
      for child in [icon, label, take, dismiss] as [UIView] { stack.addArrangedSubview(child) }
      glass.contentView.addSubview(stack)
      label.font = .preferredFont(forTextStyle: .callout)
      label.adjustsFontForContentSizeCategory = true
      label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      take.configuration?.title = "Take Over"
      take.tintColor = .systemPink
      take.accessibilityIdentifier = "remote-browser.handoff.takeOver"
      take.addAction(
        UIAction { [weak self] _ in self?.store?.takeControl() }, for: .primaryActionTriggered)
      dismiss.remoteButton("Dismiss", icon: "xmark", id: "handoff.dismiss")
      dismiss.configuration?.baseForegroundColor = .secondaryLabel
      let dismissWidth = dismiss.widthAnchor.constraint(equalToConstant: 36)
      dismissWidth.priority = .defaultHigh
      dismissWidth.isActive = true
      dismiss.heightAnchor.constraint(equalToConstant: 36).isActive = true
      dismiss.addAction(
        UIAction { [weak self] _ in
          guard let self else { return }
          dismissed = reason
          isHidden = true
          superview?.setNeedsLayout()
        }, for: .primaryActionTriggered)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
      let width = min(
        size.width, stack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width)
      let fit = stack.systemLayoutSizeFitting(
        CGSize(width: width, height: size.height),
        withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
      return CGSize(width: width, height: min(size.height, ceil(fit.height)))
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      glass.frame = bounds
      stack.frame = bounds
    }

    func setNotice(_ message: String?) {
      isHidden = message == nil
      label.text = message
      label.numberOfLines = 0
      icon.image = UIImage(systemName: "exclamationmark.bubble")
      icon.tintColor = .label
      take.isHidden = true
      dismiss.isHidden = true
    }

    func setHandoff(_ status: RemoteControlStatus, store: RemoteBrowserStore) {
      guard case .agentNeedsYou(let reason) = status.kind, reason != dismissed else {
        isHidden = true
        return
      }
      self.reason = reason
      self.store = store
      label.text = status.message
      label.numberOfLines = 2
      icon.image = UIImage(systemName: "hand.raised.fill")
      icon.tintColor = .systemPink
      take.isHidden = !status.canTakeOver
      isHidden = false
    }
  }

  /// The interactive glass is confined to controls instead of covering the page's gestures.
  final class RemoteGlass: UIVisualEffectView {
    init(interactive: Bool = true) {
      let glass = UIGlassEffect(style: .regular)
      glass.isInteractive = interactive
      super.init(effect: glass)
      cornerConfiguration = .capsule()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
  }

  extension UIButton {
    func remoteButton(_ title: String, icon: String, id: String, glass: Bool = false) {
      var style = glass ? Configuration.glass() : .plain()
      style.contentInsets = .zero
      style.image = UIImage(systemName: icon)
      style.preferredSymbolConfigurationForImage = .init(textStyle: .title3)
      style.baseForegroundColor = .label
      style.cornerStyle = .capsule
      configuration = style
      accessibilityLabel = title
      accessibilityIdentifier = "remote-browser.\(id)"
    }
  }

  /// Keeps the editing field mounted across page events so a redirect never disturbs the caret.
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
      addSubview(glass)
      for view in [menu, domain, reload, field, clear, search] as [UIView] {
        glass.contentView.addSubview(view)
      }
      addSubview(progress)
      menu.remoteButton("Page Menu", icon: "list.bullet.below.rectangle", id: "menu")
      menu.showsMenuAsPrimaryAction = true
      domain.accessibilityHint = "Edits the address"
      domain.accessibilityIdentifier = "remote-browser.address"
      domain.addTarget(self, action: #selector(beginEditing), for: .primaryActionTriggered)
      reload.addTarget(self, action: #selector(load), for: .primaryActionTriggered)
      setUpField()
      showControls()
      observation.bind {
        let navigation = store.navigation
        return State(
          url: navigation.url, loading: navigation.loading, progress: navigation.progress,
          ended: store.navigationDisabled)
      } update: { [weak self] in
        self?.update($0)
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func layoutSubviews() {
      super.layoutSubviews()
      glass.frame = bounds
      let start = CGRect(x: 0, y: 2, width: 44, height: 44)
      let end = CGRect(x: bounds.width - 44, y: 2, width: 44, height: 44)
      let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
      menu.frame = rtl ? end : start
      search.frame = menu.frame
      domain.frame = CGRect(x: 46, y: 2, width: max(0, bounds.width - 92), height: 44)
      reload.frame = rtl ? start : end
      clear.frame = reload.frame
      let extra: CGFloat = clear.isHidden ? 36 : 0
      field.frame = CGRect(
        x: rtl ? 44 - extra : 44, y: 2, width: max(0, bounds.width - 88 + extra), height: 44)
      progress.frame = CGRect(
        x: 20, y: bounds.height - 2.5, width: max(0, bounds.width - 40), height: 2.5)
    }

    private func setUpField() {
      search.contentMode = .center
      search.tintColor = .secondaryLabel
      search.isAccessibilityElement = false
      field.accessibilityIdentifier = "remote-browser.address"
      field.placeholder = "Search or enter website"
      field.autocapitalizationType = .none
      field.autocorrectionType = .no
      field.keyboardType = .webSearch
      field.returnKeyType = .go
      field.font = .preferredFont(forTextStyle: .body)
      field.adjustsFontForContentSizeCategory = true
      field.delegate = self
      field.addTarget(self, action: #selector(updateClear), for: .editingChanged)
      clear.remoteButton("Clear", icon: "xmark.circle.fill", id: "address.clear")
      clear.configuration?.baseForegroundColor = .secondaryLabel
      clear.addTarget(self, action: #selector(clearText), for: .primaryActionTriggered)
    }

    private func update(_ state: State) {
      let address = RemoteAddressDisplay(url: state.url)
      domain.configuration = address.buttonConfiguration()
      domain.accessibilityLabel =
        address.isEmpty ? "Search or enter website" : "Address, \(address.domain)"
      domain.accessibilityValue = address.isSecure ? "Secure" : nil
      domain.isEnabled = !state.ended
      if state.loading && !store.isChrome {
        reload.remoteButton("Stop", icon: "xmark", id: "stop")
      } else {
        reload.remoteButton("Reload", icon: "arrow.clockwise", id: "reload")
      }
      reload.isEnabled = !state.ended
      progress.update(loading: state.loading, progress: state.progress)
    }

    @objc private func load() { store.navigate(store.loadAction) }

    @objc private func beginEditing() {
      let url = store.navigation.url
      field.text = url == "about:blank" ? "" : url
      editing = true
      showControls()
      editingChanged?()
      field.becomeFirstResponder()
      field.selectAll(nil)
    }

    @objc private func clearText() {
      field.text = ""
      updateClear()
    }

    @objc private func updateClear() {
      clear.isHidden = !editing || field.text?.isEmpty != false
      setNeedsLayout()
    }

    private func showControls() {
      for view in [menu, domain, reload] { view.isHidden = editing }
      field.isHidden = !editing
      search.isHidden = !editing
      updateClear()
    }

    @objc func cancelEditing() {
      guard editing else { return }
      editing = false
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

  /// The same buttons live in the phone toolbar or beside the address on iPad.
  final class RemoteTouchButtons {
    private let store: RemoteBrowserStore
    private let back = UIButton()
    private let forward = UIButton()
    private let share = UIButton()
    private let control = UIButton()
    private let observation = NativeObservation()
    private var glass = false
    var toggleKeyboard: (() -> Void)?
    var buttons: [UIButton] { [back, forward, share, control] }

    private struct State: Equatable {
      let back: Bool
      let forward: Bool
      let link: URL?
      let status: RemoteControlStatus

      init(store: RemoteBrowserStore) {
        let navigation = store.navigation
        back = navigation.canGoBack && !store.navigationDisabled
        forward = navigation.canGoForward && !store.navigationDisabled
        link = RemoteAddressDisplay(url: navigation.url).isEmpty ? nil : URL(string: navigation.url)
        status = store.controlStatus
      }
    }

    init(store: RemoteBrowserStore) {
      self.store = store
      back.addAction(UIAction { _ in store.navigate(.back) }, for: .primaryActionTriggered)
      forward.addAction(UIAction { _ in store.navigate(.forward) }, for: .primaryActionTriggered)
      control.addAction(
        UIAction { [weak self] _ in
          if store.isChrome {
            self?.toggleKeyboard?()
          } else if store.controlStatus.kind == .inControl {
            store.releaseControl()
          } else if store.controlStatus.canTakeOver {
            store.takeControl()
          }
        }, for: .primaryActionTriggered)
      share.addAction(UIAction { [weak self] _ in self?.shareLink() }, for: .primaryActionTriggered)
      observation.bind {
        State(store: store)
      } update: { [weak self] state in
        self?.update(state)
      }
    }

    weak var presenter: UIViewController?

    private func shareLink() {
      guard let url = State(store: store).link else { return }
      let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
      sheet.popoverPresentationController?.sourceView = share
      sheet.popoverPresentationController?.sourceRect = share.bounds
      presenter?.present(sheet, animated: true)
    }

    func install(in parent: UIView, glass: Bool) {
      guard back.superview !== parent else { return }
      self.glass = glass
      for button in buttons { parent.addSubview(button) }
      back.remoteButton("Back", icon: "chevron.backward", id: "back", glass: glass)
      forward.remoteButton("Forward", icon: "chevron.forward", id: "forward", glass: glass)
      share.remoteButton("Share", icon: "square.and.arrow.up", id: "share", glass: glass)
      update(State(store: store))
    }

    private func update(_ state: State) {
      back.isEnabled = state.back
      forward.isEnabled = state.forward
      share.isEnabled = state.link != nil
      if store.isChrome {
        control.remoteButton(
          "Toggle Keyboard", icon: "keyboard", id: "keyboardToggle", glass: glass)
        control.isEnabled = store.canSendInput
        return
      }
      let status = state.status
      if status.kind == .inControl {
        control.remoteButton(
          "Hand Back to Agent", icon: "hand.point.up.left.fill", id: "handBack", glass: glass)
        control.configuration?.baseForegroundColor = .tintColor
        control.configuration?.background.backgroundColor = .tintColor.withAlphaComponent(0.18)
        control.configuration?.background.backgroundInsets = .init(
          top: 5, leading: 0, bottom: 5, trailing: 0)
      } else if status.canTakeOver {
        let icon = status.needsYou ? "hand.raised.fill" : "hand.point.up.left"
        control.remoteButton("Take Over", icon: icon, id: "takeOver", glass: glass)
        if status.needsYou { control.configuration?.baseForegroundColor = .systemPink }
      } else {
        let icon = status.kind == .viewing ? "eye" : "hand.point.up.left"
        control.remoteButton(status.message, icon: icon, id: "control", glass: glass)
      }
      control.accessibilityValue = status.message
      control.isEnabled = status.canTakeOver || status.kind == .inControl
    }
  }

  extension RemoteBrowserStore {
    var controlStatus: RemoteControlStatus {
      RemoteControlStatus(connection: snapshot.connection, control: snapshot.control)
    }
  }

  /// Safari's page menu, including the remote driver's control and viewport actions.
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
        status = store.controlStatus
        hasLink = !RemoteAddressDisplay(url: store.navigation.url).isEmpty
        zoom = store.zoomPercent
        mode = store.viewportMode
        canControl = store.canSendInput
        profile = store.profile
        chrome = store.snapshot.chrome
      }
    }

    func makeMenu() -> UIMenu {
      let state = State(store: store)
      var groups: [UIMenuElement] = []
      if let showSessions {
        groups.append(
          action("Sessions", icon: "sidebar.leading", id: "menu.sessions", perform: showSessions))
      }
      if store.isChrome {
        if let chrome = state.chrome {
          groups.append(chromeMenu(chrome, canControl: state.canControl))
        }
      } else {
        groups.append(control(state.status))
      }
      groups.append(linkMenu(state))
      if store.isChrome {
        if state.canControl {
          groups.append(
            action("Paste in Page", icon: "doc.on.clipboard", id: "chrome.paste") { [store] in
              store.paste()
            })
        }
        return UIMenu(children: groups)
      }
      groups.append(
        UIMenu(
          options: .displayInline,
          children: [
            viewport(state),
            siteButton(state.mode),
            action(
              "Video Settings", icon: "slider.horizontal.3", id: "video", perform: showVideoSettings
            ),
          ]))
      groups.append(
        UIMenu(
          options: .displayInline,
          children: [
            action("Profile: \(state.profile)", icon: "server.rack", id: "profile", enabled: false)
            {}
          ]))
      return UIMenu(children: groups)
    }

    private func linkMenu(_ state: State) -> UIMenu {
      var links = [
        action("Copy Link", icon: "link", id: "copyLink", enabled: state.hasLink) { [store] in
          store.pasteboard.write(store.navigation.url)
        }
      ]
      if let percent = state.zoom {
        links.append(
          action(
            "Reset Zoom (\(percent)%)", icon: "arrow.down.right.and.arrow.up.left", id: "resetZoom"
          ) { [store] in
            store.resetZoom()
          })
      }
      return UIMenu(options: .displayInline, children: links)
    }

    private func chromeMenu(_ chrome: ChromeBrowserState, canControl: Bool) -> UIMenu {
      let commands = ChromePageCommand.menu(chrome).enumerated().map { index, command in
        let item = action(
          command.title, icon: command.symbol, id: "chrome.\(index)", enabled: canControl
        ) { [store] in store.chromeTab(command.action) }
        if command.selected { item.state = .on }
        if case .close = command.action { item.attributes.insert(.destructive) }
        return item
      }
      return UIMenu(title: "Chrome Tabs", options: .displayInline, children: commands)
    }

    private func control(_ status: RemoteControlStatus) -> UIMenuElement {
      let button: UIAction
      if status.kind == .inControl {
        button = action("Hand Back to Agent", icon: "hand.point.up.left.fill", id: "menu.handBack")
        { [store] in
          store.releaseControl()
        }
      } else if status.canTakeOver {
        button = action("Take Over", icon: "hand.point.up.left", id: "menu.takeOver") { [store] in
          store.takeControl()
        }
      } else {
        return action(status.message, icon: "eye", id: "menu.control", enabled: false) {}
      }
      return UIMenu(title: status.message, options: .displayInline, children: [button])
    }

    private func siteButton(_ mode: RemoteViewportMode) -> UIAction {
      let site = mode.requestsMobileSite
      return action(
        site ? "Request Desktop Website" : "Request Mobile Website",
        icon: site ? "desktopcomputer" : "iphone",
        id: "viewport.mobileSite", enabled: mode.isMobile
      ) { [store] in store.requestMobileWebsite(!site) }
    }

    private func viewport(_ state: State) -> UIMenu {
      let current = state.mode
      func choice(_ mode: RemoteViewportMode, id: String, icon: String? = nil) -> UIAction {
        let item = action(mode.title, icon: icon, id: "viewport.\(id)") { [store] in
          store.viewportMode = mode
        }
        item.state = current == mode ? .on : .off
        return item
      }
      var presets = RemoteViewportMode.presets.map {
        choice(.fixed($0), id: "preset.\($0.width)x\($0.height)")
      }
      presets.append(
        action("Custom Size…", icon: "pencil", id: "viewport.custom", perform: editCustomSize))
      let fixed = UIMenu(
        title: current.fixedTitle, image: UIImage(systemName: "ruler"),
        identifier: .init("remote-browser.viewport.fixed"), children: presets)
      let mobile = RemoteViewportMode.mobile(site: current.requestsMobileSite)
      var items: [UIMenuElement] = [
        choice(.keep, id: "keep", icon: RemoteViewportMode.keep.icon),
        choice(.fitWindow, id: "fit", icon: RemoteViewportMode.fitWindow.icon),
        fixed, choice(mobile, id: "mobile", icon: mobile.icon),
      ]
      if !state.canControl {
        items.append(
          action("Applies while you are in control", id: "viewport.note", enabled: false) {})
      }
      return UIMenu(
        title: "Viewport: \(current.title)", image: UIImage(systemName: "aspectratio"),
        identifier: .init("remote-browser.viewport"), children: items)
    }

    private func action(
      _ title: String, icon: String? = nil, id: String, enabled: Bool = true,
      perform: @escaping @MainActor () -> Void
    ) -> UIAction {
      let identifier = "remote-browser.\(id)"
      let action = UIAction(
        title: title, image: icon.flatMap { UIImage(systemName: $0) },
        identifier: UIAction.Identifier(identifier), attributes: enabled ? [] : .disabled
      ) { _ in perform() }
      action.accessibilityIdentifier = identifier
      return action
    }
  }

  final class RemoteCustomSizeSheet: UITableViewController {
    private let widthField = UITextField()
    private let heightField = UITextField()
    private let sharp = UISwitch()
    private let apply: (RemoteViewportSize) -> Void

    init(initial: RemoteViewportSize, apply: @escaping (RemoteViewportSize) -> Void) {
      self.apply = apply
      super.init(style: .insetGrouped)
      title = "Custom Size"
      navigationItem.leftBarButtonItem = UIBarButtonItem(
        systemItem: .cancel,
        primaryAction: UIAction { [weak self] _ in
          self?.dismiss(animated: true)
        })
      let save = UIBarButtonItem(
        title: "Apply", style: .prominent, target: self, action: #selector(save))
      save.accessibilityIdentifier = "remote-browser.viewport.custom.apply"
      navigationItem.rightBarButtonItem = save
      configure(widthField, title: "Width", value: initial.width)
      configure(heightField, title: "Height", value: initial.height)
      sharp.accessibilityLabel = "Sharp Text (2× pixels)"
      sharp.accessibilityIdentifier = "remote-browser.viewport.custom.sharp"
      sharp.isOn = initial.dpr > 1
      validateFields()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func configure(_ field: UITextField, title: String, value: Int) {
      field.text = value.formatted()
      field.textAlignment = .right
      field.accessibilityLabel = title
      field.accessibilityIdentifier = "remote-browser.viewport.custom.\(title.lowercased())"
      field.keyboardType = .numberPad
      field.clearsOnBeginEditing = false
      field.placeholder = title
      field.frame.size = CGSize(width: 125, height: 44)
      field.addTarget(self, action: #selector(validateFields), for: .editingChanged)
    }

    private var size: RemoteViewportSize? {
      RemoteSizeForm.parse(
        width: widthField.text ?? "", height: heightField.text ?? "", sharp: sharp.isOn)
    }

    @objc private func validateFields() {
      navigationItem.rightBarButtonItem?.isEnabled = size != nil
    }

    @objc private func save() {
      guard let size else { return }
      apply(size)
      dismiss(animated: true)
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 2 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
      section == 0 ? 2 : 1
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int)
      -> String?
    {
      section == 0 ? "Remote size in CSS pixels" : nil
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int)
      -> String?
    {
      section == 0 ? "200 to 3840 pixels on each side." : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath)
      -> UITableViewCell
    {
      let cell = UITableViewCell()
      cell.selectionStyle = .none
      let control: UIControl =
        indexPath.section == 1 ? sharp : (indexPath.row == 0 ? widthField : heightField)
      var content = cell.defaultContentConfiguration()
      content.text = control.accessibilityLabel
      cell.contentConfiguration = content
      cell.accessoryView = control
      return cell
    }
  }
#endif
