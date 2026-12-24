#if os(iOS)
  import OmnigentCoreFFI
  import OmnigentPlatform
  import UIKit

  /// The tap target covering a chat while its temporary sidebar is open.
  struct PhoneSidebarBackdrop: NativeControlConfiguration {
    let layout: PhoneSidebarLayout
    let shown: Bool
    let close: () -> Void

    typealias Coordinator = Void
    typealias Control = Button
    func makeControl(context: Context) -> Button { Button(frame: .zero) }

    func refresh(_ button: Button, context: Context) {
      button.close = close
      button.semanticContentAttribute =
        context.environment.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      button.accessibilityLabel = String(
        localized: "Close sidebar", locale: context.environment.locale)
      button.edge.isHidden = layout != .folded
      button.backgroundColor = UIColor.black.withAlphaComponent(layout == .drawer ? 0.24 : 0.06)
      button.isEnabled = shown
      button.isAccessibilityElement = shown
      let alpha: CGFloat = shown ? 1 : 0
      guard button.alpha != alpha else { return }
      if context.environment.accessibilityReduceMotion || button.window == nil {
        button.alpha = alpha
      } else {
        UIView.animate(
          withDuration: Theme.Motion.feedback, delay: 0, options: .beginFromCurrentState
        ) {
          button.alpha = alpha
        }
      }
    }

    final class Button: TouchPrimaryActionButton {
      fileprivate let edge = UIView()
      fileprivate var close: (() -> Void)?

      override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "phone-sidebar-dismiss"
        alpha = 0
        addTarget(self, action: #selector(dismiss), for: .primaryActionTriggered)
        edge.backgroundColor = UIColor.black.withAlphaComponent(0.12)
        edge.isUserInteractionEnabled = false
        edge.isAccessibilityElement = false
        edge.layer.shadowColor = UIColor.black.cgColor
        edge.layer.shadowOpacity = 0.25
        edge.layer.shadowOffset = .zero
        edge.layer.shadowRadius = 3
        addSubview(edge)
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { nil }

      override func layoutSubviews() {
        super.layoutSubviews()
        edge.place(x: 0, y: 0, width: 1, height: bounds.height)
        if edge.layer.shadowPath?.boundingBox != edge.bounds {
          edge.layer.shadowPath = UIBezierPath(rect: edge.bounds).cgPath
        }
      }

      @objc private func dismiss() { close?() }
    }
  }

  /// A single glass row on the cover and in portrait, with a trailing rail on the open display.
  final class PhoneWorkspaceHeader: NativeLayoutView {
    private let surface = ThemeBackdrop(.glass(), in: .init(), radius: 21)
    private let controlsViewport = UIScrollView()
    private let toggleButton = ContentAction(
      "Open sidebar", symbol: "sidebar.leading", iconOnly: true, in: .init()
    ) {}
    private let projectButton = ContentAction(
      "Projects", symbol: "folder", iconOnly: true, in: .init()
    ) {}
    private let add = ContentAction("New Tab", symbol: "plus", iconOnly: true, in: .init()) {}
    private let titleLabel = NativeLabel(lines: 1)
    private let strip = NativeSlot(frame: .zero)
    private let controls = NativeSlot(frame: .zero)
    private let conversation = NativeSlot(frame: .zero)
    private let inspector = NativeSlot(frame: .zero)
    private let harness = NativeSlot(frame: .zero)
    private var hadTabs = false
    private var vertical = false
    private var rtl = false
    var toggle: (() -> Void)?
    var projects: (() -> Void)?

    override init(frame: CGRect) {
      super.init(frame: frame)
      toggleButton.identify("phone-sidebar-toggle")
      projectButton.identify("phone-folded-projects")
      add.identify("phone-new-tab")
      toggleButton.invoke = { [weak self] in self?.toggle?() }
      projectButton.invoke = { [weak self] in self?.projects?() }
      titleLabel.align(.center)
      for button in [toggleButton, projectButton, add] {
        button.tintColor = .label
        button.configuration?.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(
          pointSize: 15)
      }
      addSubview(surface)
      addSubview(controlsViewport)
      controlsViewport.contentInsetAdjustmentBehavior = .never
      controlsViewport.delaysContentTouches = false
      controlsViewport.showsVerticalScrollIndicator = false
      for child in [
        toggleButton, projectButton, titleLabel, strip, add, controls, conversation,
        inspector, harness,
      ] {
        controlsViewport.addSubview(child)
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func sidebarShown(_ shown: Bool) {
      toggleButton.accessibilityLabel = shown ? "Close sidebar" : "Open sidebar"
    }

    func title(_ title: String, subtitle: String) {
      titleLabel.value = title
      titleLabel.accessibilityValue = subtitle
    }

    func configure(
      _ tabs: TabStripContent?, session: ConversationToolbarItems?,
      showProjects: Bool, in context: NativeViewContext
    ) {
      vertical = context.usesVerticalSessionToolbar
      rtl = context.isRightToLeft
      surface.configure(.glass(), in: context, radius: 21)
      titleLabel.font = context.font(.subheadline, weight: .semibold)
      titleLabel.isHidden = vertical || context.tabsInTitlebar
      projectButton.isHidden = !showProjects
      strip.showStrip(context.tabsInTitlebar ? tabs : nil, in: context)
      strip.isHidden = strip.content == nil
      add.isHidden = tabs == nil || (!vertical && !context.usesPhoneTabMenu)
      add.invoke = { tabs?.actions.newTab() }
      if let tabs {
        let buttons: TabStripControls
        if context.usesPhoneTabMenu {
          buttons = TabStripControls(menuFor: tabs, session: session)
        } else if !context.tabsInTitlebar {
          buttons = TabStripControls(switcherFor: tabs)
        } else {
          buttons = TabStripControls(state: tabs.state, actions: tabs.actions)
        }
        if let content = controls.content, hadTabs {
          buttons.update(content, in: context)
        } else {
          controls.content = buttons.makeView(in: context)
        }
      } else {
        controls.content = context.sessionlessNewTab?(context)
      }
      hadTabs = tabs != nil
      controls.isHidden = controls.content == nil
      conversation.showConversation(context.usesPhoneTabMenu ? nil : session, in: context)
      conversation.isHidden = conversation.content == nil
      if let session, vertical {
        inspector.content = PhoneInspectorToggle(isPresented: session.showsInspector).makeView(
          in: context)
        harness.content = session.harnessMenus.map {
          SessionHarnessToolbar(menus: $0, sessionID: session.state.header.id).makeView(in: context)
        }
      } else {
        inspector.content = nil
        harness.content = nil
      }
      inspector.isHidden = inspector.content == nil
      harness.isHidden = harness.content == nil
      requestLayout()
    }

    override func arrange(in rect: CGRect) {
      controlsViewport.place(in: rect)
      if vertical {
        var cursor = rect.minY + 4
        for view in [toggleButton, projectButton, controls, add, inspector, harness, conversation]
        where !view.isHidden {
          let height = view === harness ? view.contentSizeThatFits(width: rect.width).height : 44
          view.place(in: CGRect(x: rect.minX, y: cursor, width: rect.width, height: height))
          cursor += height + 3
        }
        let height = cursor + 1
        controlsViewport.contentSize = CGSize(width: rect.width, height: height)
        controlsViewport.isScrollEnabled = height > rect.height
        if !controlsViewport.isScrollEnabled { controlsViewport.contentOffset = .zero }
        surface.place(
          in: CGRect(x: rect.minX, y: 0, width: rect.width, height: min(rect.height, height)))
        return
      }
      controlsViewport.isScrollEnabled = false
      controlsViewport.contentSize = rect.size
      controlsViewport.contentOffset = .zero
      let row = rect.insetBy(dx: 5, dy: 0)
      surface.place(in: row.insetBy(dx: 0, dy: 1))
      var leading: CGFloat = 0
      var trailing = row.width
      func place(_ view: UIView, from start: CGFloat, width: CGFloat) {
        let origin = rtl ? row.maxX - start - width : row.minX + start
        view.place(in: CGRect(x: origin, y: row.minY, width: max(0, width), height: row.height))
      }
      for button in [toggleButton, projectButton] where !button.isHidden {
        place(button, from: leading, width: 44)
        leading += 44
      }
      for action in [conversation, controls, add] where !action.isHidden {
        let width = max(44, action.contentSizeThatFits(height: row.height).width)
        trailing -= width
        place(action, from: trailing, width: width)
      }
      place(strip.isHidden ? titleLabel : strip, from: leading, width: max(0, trailing - leading))
    }
  }

  enum PhoneSidebarLayout: Equatable {
    case folded, drawer, columns

    init(posture: HingePosture, width: CGFloat) {
      if posture == .closed {
        self = .folded
      } else {
        // A keyboard changes height. Keep the two columns while they both have room.
        self = width >= 760 ? .columns : .drawer
      }
    }

    func sidebarWidth(in width: CGFloat) -> CGFloat {
      switch self {
      case .folded: max(0, width - 24)
      case .drawer: min(320, (width * 0.48).rounded())
      case .columns: min(320, width)
      }
    }
  }

  struct PhoneSidebarVisibility {
    var temporary = false
    var columns = true

    subscript(layout: PhoneSidebarLayout) -> Bool {
      get { layout == .columns ? columns : temporary }
      set {
        if layout == .columns { columns = newValue } else { temporary = newValue }
      }
    }
  }

  /// Repositions the same detail view for folded, drawer and side-by-side configurations.
  final class WorkspaceColumns: NativeLayoutView {
    let columns: ShellColumns
    let detail = NativeSlot(frame: .zero)
    let section = NativeValue<PhoneSidebarSection>.local(.home)
    var onLayoutChange: (() -> Void)?
    var onPeekChange: (() -> Void)?
    private var context = NativeViewContext()
    private let sidebar = NativeSlot(frame: .zero)
    private let leading = UIView()
    private let divider = UIView()
    let page = UIView()
    private let backdrop = NativeSlot(frame: .zero)
    private let header = PhoneWorkspaceHeader(frame: .zero)
    private var visibility = PhoneSidebarVisibility()
    private var placement: Placement?
    private var initialized = false
    private var destination: SidebarDestination?
    private var pending = false
    private var backdropLayout: PhoneSidebarLayout?
    private var covered = false
    private var tabs: TabStripContent?
    private var items: ConversationToolbarItems?

    init(columns: ShellColumns) {
      self.columns = columns
      super.init(frame: .zero)
      clipsToBounds = true
      divider.backgroundColor = PhoneSidebarStyle.divider
      leading.backgroundColor = PhoneSidebarStyle.surface
      leading.addSubview(sidebar)
      leading.addSubview(divider)
      page.backgroundColor = .systemBackground
      page.addSubview(detail)
      page.addSubview(header)
      page.addSubview(backdrop)
      addSubview(leading)
      addSubview(page)
      header.toggle = { [weak self] in self?.toggle() }
      header.projects = { [weak self] in
        self?.section.value = .projects
        self?.setSidebar(true)
      }
      let edge = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(openFromEdge(_:)))
      edge.edges = .left
      addGestureRecognizer(edge)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func prepare(in context: NativeViewContext) {
      self.context = context
      backdropLayout = nil
      let rtl = context.isRightToLeft
      semanticContentAttribute = rtl ? .forceRightToLeft : .forceLeftToRight
      for case let edge as UIScreenEdgePanGestureRecognizer in gestureRecognizers ?? [] {
        edge.edges = rtl ? .right : .left
      }
      if bounds.width > 0 { placement = placement(for: bounds.size) }
      requestLayout()
    }

    private struct Placement: Equatable {
      var layout: PhoneSidebarLayout
      var vertical: Bool
      var compact: Bool
      var short: Bool
      var usesMenu: Bool
    }

    private func placement(for size: CGSize) -> Placement {
      let phone = traitCollection.userInterfaceIdiom == .phone
      let hinge = context.hasDeviceHinge
      let small =
        ShortWindowLayout.horizontalClass(
          horizontal: traitCollection.horizontalSizeClass,
          vertical: traitCollection.verticalSizeClass) == .compact || size.width < 560
      // The keyboard shortens the panes but leaves the enclosing workspace unchanged.
      let display = superview?.bounds.size ?? size
      let vertical = hinge && display.width > display.height && context.hingePosture != .closed
      let layout =
        hinge
        ? PhoneSidebarLayout(posture: context.hingePosture, width: size.width)
        : (small || phone ? .folded : .columns)
      return Placement(
        layout: layout, vertical: vertical, compact: small, short: size.height < 320,
        usesMenu: !vertical && (hinge || phone))
    }

    private var current: Placement { placement ?? placement(for: bounds.size) }

    func destination(_ selection: NativeValue<SidebarDestination?>) -> NativeValue<
      SidebarDestination?
    > {
      NativeValue(
        get: { selection.value },
        set: { [weak self] value in
          selection.value = value
          if value != nil, self?.current.layout != .columns { self?.closeSidebar() }
        })
    }

    func selected(_ destination: SidebarDestination?) {
      guard !initialized || self.destination != destination else { return }
      self.destination = destination
      initialized = true
      visibility.temporary = destination == nil
      configureHeader()
      requestLayout()
    }

    func toggle() { setSidebar(!visibility[current.layout]) }
    func closeSidebar() { setSidebar(false) }

    @objc private func openFromEdge(_ gesture: UIScreenEdgePanGestureRecognizer) {
      guard gesture.state == .ended, !visibility[current.layout] else { return }
      let translation = gesture.translation(in: self).x
      if (context.isRightToLeft ? -translation : translation) > 36 { setSidebar(true) }
    }

    override func accessibilityPerformEscape() -> Bool {
      guard current.layout != .columns, visibility.temporary else { return false }
      closeSidebar()
      return true
    }

    private func setSidebar(_ shown: Bool) {
      let layout = current.layout
      guard visibility[layout] != shown else { return }
      layoutIfNeeded()
      visibility[layout] = shown
      header.sidebarShown(shown)
      requestLayout()
      guard layout != .columns, !context.accessibilityReduceMotion, window != nil else { return }
      UIView.animate(
        withDuration: Theme.Motion.disclosure, delay: 0,
        options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]
      ) { self.layoutIfNeeded() }
    }

    func installCanvas(_ canvas: ThemeBackdrop) {
      page.insertSubview(canvas, at: 0)
      canvas.frame = page.bounds
    }

    func installInShell(_ shell: NativeView) {
      shell.keyboardLayoutGuide.usesBottomSafeArea = false
      translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        leadingAnchor.constraint(equalTo: shell.leadingAnchor),
        trailingAnchor.constraint(equalTo: shell.trailingAnchor),
        topAnchor.constraint(equalTo: shell.topAnchor),
        bottomAnchor.constraint(equalTo: shell.keyboardLayoutGuide.topAnchor),
      ])
    }

    func placeInShell(_ rect: CGRect) {}

    func showSidebar(_ input: SidebarView, in context: NativeViewContext) {
      var configured = input
      if context.hasDeviceHinge {
        configured = configured.phoneNavigation(section) { [weak self] in self?.closeSidebar() }
      }
      sidebar.showSidebar(configured, in: context)
    }

    func showTabs(_ tabs: TabStripContent?, in context: NativeViewContext) {
      self.tabs = tabs
      configureHeader()
    }

    func detailContext(_ context: NativeViewContext) -> NativeViewContext {
      let position = current
      var values = context
      values.usesVerticalSessionToolbar = position.vertical
      values.usesCompactHeightComposer = position.short && position.compact
      values.usesPhoneTabMenu = position.usesMenu && tabs != nil
      values.tabsInTitlebar =
        tabs != nil && (position.usesMenu || (!position.compact && !position.vertical))
      if position.compact { values.layoutWidth = .compact }
      return values
    }

    func title(_ title: String, subtitle: String) { header.title(title, subtitle: subtitle) }

    func showConversation(_ items: ConversationToolbarItems?) {
      self.items = items
      configureHeader()
    }

    private func configureHeader() {
      let position = current
      header.sidebarShown(visibility[position.layout])
      header.configure(
        tabs, session: items,
        showProjects: context.hasDeviceHinge && position.layout == .folded && destination == nil,
        in: detailContext(context))
      requestLayout()
    }

    override func arrange(in rect: CGRect) {
      guard rect.width > 0, rect.height > 0 else { return }
      let next = placement(for: rect.size)
      if placement != next {
        placement = next
        if !pending {
          pending = true
          Task { @MainActor [weak self] in
            self?.pending = false
            self?.onLayoutChange?()
          }
        }
      }
      let rtl = context.isRightToLeft
      let layout = next.layout
      let shown = visibility[layout]
      let obscured = shown && layout != .columns
      let span =
        context.hasDeviceHinge
        ? layout.sidebarWidth(in: rect.width)
        : layout == .columns ? min(320, (rect.width * 0.34).rounded()) : rect.width
      let offset = shown && layout != .drawer ? span : 0
      let width = layout == .columns ? max(0, rect.width - offset) : rect.width
      let travel = layout == .drawer && !shown ? -span : 0
      let sideX = rtl ? rect.width - span - travel : travel
      leading.place(in: CGRect(x: sideX, y: 0, width: span, height: rect.height))
      leading.layer.zPosition = layout == .drawer ? 1 : 0
      leading.isUserInteractionEnabled = shown
      leading.accessibilityElementsHidden = !shown
      sidebar.place(in: leading.bounds)
      divider.place(in: CGRect(x: rtl ? 0 : max(0, span - 1), y: 0, width: 1, height: rect.height))
      page.place(
        in: CGRect(
          x: rtl ? rect.width - width - offset : offset, y: 0,
          width: width, height: rect.height))
      updateBackdrop(for: layout, obscured: obscured)
      layoutPage(next, sidebarVisible: shown && layout == .columns, rtl: rtl)
    }

  }

  extension WorkspaceColumns {
    private func layoutPage(_ next: Placement, sidebarVisible: Bool, rtl: Bool) {
      var safe = safeAreaInsets
      if sidebarVisible {
        if rtl { safe.right = 0 } else { safe.left = 0 }
      }
      var insets = safe
      if context.hasDeviceHinge, case .session = destination {
        insets = page.belowCornerInsets(safe)
      }
      let frame = page.bounds.inset(by: next.vertical ? insets : safe)
      placeHeader(vertical: next.vertical, rtl: rtl, area: frame)
      if next.vertical {
        if rtl {
          insets.left = max(insets.left, header.frame.maxX + 4)
        } else {
          insets.right = max(insets.right, page.bounds.width - header.frame.minX + 4)
        }
      } else {
        insets.top = header.frame.maxY + 4
      }
      detail.place(in: page.bounds.inset(by: insets))
    }

    private func updateBackdrop(for layout: PhoneSidebarLayout, obscured: Bool) {
      if backdropLayout != layout || covered != obscured {
        backdropLayout = layout
        covered = obscured
        let overlay = PhoneSidebarBackdrop(layout: layout, shown: obscured) { [weak self] in
          self?.closeSidebar()
        }
        backdrop.mount(overlay, in: context)
      }
      backdrop.isUserInteractionEnabled = obscured
      backdrop.place(in: page.bounds)
      detail.accessibilityElementsHidden = obscured
      header.accessibilityElementsHidden = obscured
      detail.isUserInteractionEnabled = !obscured
      header.isUserInteractionEnabled = !obscured
    }

    private func placeHeader(vertical: Bool, rtl: Bool, area: CGRect) {
      if vertical {
        let rail: CGFloat = 46
        let origin = rtl ? area.minX + 6 : area.maxX - rail - 6
        let column = CGRect(x: origin, y: area.minY, width: rail, height: area.height)
        let covered = page.topCornerOcclusions.filter { column.intersects($0) }.map(\.maxY).max()
        let top = max(area.minY, covered ?? 0) + 8
        header.place(
          in: CGRect(x: origin, y: top, width: rail, height: max(0, area.maxY - top - 8)))
      } else {
        let gutter: CGFloat = area.minY == 0 ? 12 : 0
        let left = area.minX == 0 ? gutter : 0
        let right = area.maxX == page.bounds.maxX ? gutter : 0
        header.place(
          in: CGRect(
            x: area.minX + left, y: area.minY + 4, width: max(0, area.width - left - right),
            height: 44))
      }
    }
  }
#endif
