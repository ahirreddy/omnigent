#if os(iOS)
  import OmnigentBrowser
  import OmnigentCoreFFI
  import UIKit
  import OmnigentPlatform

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
#endif
