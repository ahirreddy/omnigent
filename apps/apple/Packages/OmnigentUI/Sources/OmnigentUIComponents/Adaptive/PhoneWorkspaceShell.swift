import OmnigentPlatform

#if os(iOS)
  import UIKit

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

    func showSidebar(_ input: SidebarView, in context: NativeViewContext) {
      sidebar.showSidebar(input, in: context)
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
