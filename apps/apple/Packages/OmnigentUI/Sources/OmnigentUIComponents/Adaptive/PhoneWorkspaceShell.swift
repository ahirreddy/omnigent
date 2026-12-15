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
    private let page = UIView()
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
      var usesMenu: Bool
    }

    private func placement(for size: CGSize) -> Placement {
      let phone = traitCollection.userInterfaceIdiom == .phone
      let hinge = context.hasDeviceHinge
      let short = traitCollection.verticalSizeClass == .compact
      let small =
        ShortWindowLayout.horizontalClass(
          horizontal: traitCollection.horizontalSizeClass,
          vertical: traitCollection.verticalSizeClass) == .compact || size.width < 560
      let vertical = hinge && size.width > size.height && context.hingePosture != .closed
      let layout =
        hinge
        ? PhoneSidebarLayout(posture: context.hingePosture, width: size.width)
        : (small || phone ? .folded : .columns)
      return Placement(
        layout: layout, vertical: vertical, compact: small,
        usesMenu: hinge ? !vertical : phone && !short)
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
      let safe = safeAreaInsets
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
      var margins = safe
      if rtl { margins.left = 0 } else { margins.right = 0 }
      sidebar.place(in: leading.bounds.inset(by: margins))
      divider.place(in: CGRect(x: rtl ? 0 : max(0, span - 1), y: 0, width: 1, height: rect.height))
      page.place(
        in: CGRect(
          x: rtl ? rect.width - width - offset : offset, y: 0,
          width: width, height: rect.height))
      updateBackdrop(for: layout, obscured: obscured)
      var insets = safe
      if layout == .columns, shown {
        if rtl { insets.right = 0 } else { insets.left = 0 }
      }
      placeHeader(
        vertical: next.vertical, rtl: rtl, size: CGSize(width: width, height: rect.height),
        insets: &insets)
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

    private func placeHeader(
      vertical: Bool, rtl: Bool, size: CGSize, insets: inout UIEdgeInsets
    ) {
      if vertical {
        let rail: CGFloat = 46
        let origin = rtl ? max(0, insets.left - rail) : size.width - max(rail, insets.right)
        header.place(
          in: CGRect(
            x: origin, y: insets.top + 8, width: rail,
            height: max(0, size.height - insets.top - insets.bottom - 16)))
        if rtl {
          insets.left = max(rail, insets.left)
        } else {
          insets.right = max(rail, insets.right)
        }
      } else {
        let height: CGFloat = 44
        header.place(
          in: CGRect(
            x: insets.left, y: insets.top, width: max(0, size.width - insets.left - insets.right),
            height: height))
        insets.top += height
      }
    }
  }
#endif
