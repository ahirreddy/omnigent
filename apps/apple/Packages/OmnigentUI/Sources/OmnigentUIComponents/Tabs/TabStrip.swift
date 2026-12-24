public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The window's tab strip: pinned tabs (icon only) on the left, then the other tabs, which
/// shrink to fit and scroll once they reach their minimum width, then New Tab and the tab
/// overview menu.
///
/// In the titlebar (``AppShell`` puts it in the window's toolbar row) it has no bar of its own;
/// its empty space drags the window and a double-click there zooms it, like the titlebar. As a
/// bar of its own it sits above the content.
///
/// A split window's strip has a section per pane, sized like the panes below it, so each tab
/// sits over the pane that shows it.
///
/// On the Mac, drag a tab sideways to reorder it, and onto the other section or the other pane
/// to move it there. In a window that is not split, either edge of the content shows it in that
/// pane and the middle of the content moves it to a new window.
public struct TabStrip {
  let state: TabsState
  let actions: TabActions
  let isInTitlebar: Bool
  let includesControls: Bool

  /// Creates the strip.
  /// - Parameters:
  ///   - state: The window's tabs.
  ///   - actions: What the tabs do.
  ///   - isInTitlebar: The strip sits in the titlebar row rather than in a bar of its own.
  ///   - includesControls: New Tab and the overview menu follow the tabs; `false` when the host
  ///     shows ``TabStripControls`` elsewhere (the titlebar puts them by its trailing items).
  public init(
    state: TabsState, actions: TabActions, isInTitlebar: Bool = false, includesControls: Bool = true
  ) {
    self.state = state
    self.actions = actions
    self.isInTitlebar = isInTitlebar
    self.includesControls = includesControls
  }

  /// Creates the pinned and scrolling tab sections.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = TabStripSurface()
    view.show(self, in: context)
    return view
  }

  /// Applies the latest selection and status to the existing tab buttons.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? TabStripSurface)?.show(self, in: context)
  }

  /// Widths for `count` unpinned tabs in `available` points: equal shares between the minimum
  /// and maximum width, except that once they shrink the selected tab keeps room for its title
  /// (the titlebar shows no other). Tabs that do not fit at the minimum scroll.
  /// - Parameters:
  ///   - available: The strip's width for unpinned tabs.
  ///   - count: Unpinned tabs.
  ///   - includesSelected: The selected tab is among them.
  ///   - compact: Phone title tabs share the width equally and keep their commands in More.
  /// - Returns: The selected tab's width and every other tab's.
  static func widths(available: CGFloat, count: Int, includesSelected: Bool, compact: Bool = false)
    -> (selected: CGFloat, other: CGFloat)
  {
    guard count > 0, available > 0 else { return (TabMetrics.maxWidth, TabMetrics.maxWidth) }
    let gaps = TabMetrics.spacing * CGFloat(count - 1)
    let share = ((available - gaps) / CGFloat(count)).rounded(.down)
    if compact {
      let width = min(available, TabMetrics.maxWidth, max(TabMetrics.compactMinWidth, share))
      return (width, width)
    }
    let even = clamp(share)
    guard includesSelected, count > 1, even < TabMetrics.selectedWidth else { return (even, even) }
    // The others never go below the minimum: past that the strip scrolls. The selected tab
    // never outgrows a narrow section, so its title stays in view.
    let selected = min(TabMetrics.selectedWidth, max(TabMetrics.minWidth, available))
    let other = clamp(((available - gaps - selected) / CGFloat(count - 1)).rounded(.down))
    return (selected, other)
  }

  private static func clamp(_ width: CGFloat) -> CGFloat {
    min(TabMetrics.maxWidth, max(TabMetrics.minWidth, width))
  }

  /// The left section's width: up to the panes' divider when it is under the strip, so each
  /// tab sits over its pane, else the left pane's share. Either section keeps at least
  /// ``TabMetrics/sectionMinWidth`` (where the strip is narrower than the panes, as in iPad
  /// portrait, the right section would otherwise clip its tab's title).
  /// - Parameters:
  ///   - sections: Both sections' frame, global.
  ///   - dividerX: The panes' divider, global.
  ///   - fraction: The left pane's share.
  /// - Returns: The width.
  static func leadingSectionWidth(sections: CGRect, dividerX: CGFloat?, fraction: Double)
    -> CGFloat
  {
    // The divider between the sections and the spacing either side of it.
    let gap = Theme.Spacing.extraSmall * 2 + 1
    let room = sections.width - gap
    let minimum = TabMetrics.sectionMinWidth
    guard room > minimum * 2 else { return max(0, room / 2).rounded(.down) }
    let wanted =
      dividerX.map { $0 - sections.minX - Theme.Spacing.extraSmall }
      ?? sections.width * fraction - Theme.Spacing.extraSmall
    return min(max(wanted, minimum), room - minimum).rounded(.down)
  }

  /// Whether a dragged tab may swap with its neighbour: a session's tabs never pass the primary
  /// chat that leads them.
  /// - Parameters:
  ///   - tab: The dragged tab.
  ///   - neighbour: The tab it would pass.
  ///   - forward: The drag is toward the end of the strip.
  /// - Returns: Whether the swap is allowed.
  static func canSwap(_ tab: TabItemState, with neighbour: TabItemState, forward: Bool) -> Bool {
    guard !forward, neighbour.leadsGroup, !tab.leadsGroup, let group = tab.groupID else {
      return true
    }
    return neighbour.groupID != group
  }

}

/// A tab being dragged.
struct TabDrag: Equatable {
  /// How far below the strip a release tears the tab off.
  static let tearDistance: CGFloat = 56

  let id: String
  /// Horizontal distance already absorbed by swaps with neighbours.
  var shift: CGFloat = 0
  var offset: CGFloat = 0
  var lift: CGFloat = 0
  var isTearing = false

  /// Where the pointer is.
  struct Pointer {
    /// The drag so far.
    var translation: CGSize
    /// The pointer, global.
    var location: CGPoint
  }

  /// Where the tab can land outside the strip.
  struct Drops {
    /// The content's view of the drag.
    var tracker: TabDragTracker?
    /// The other pane, while the pointer is over its section of the strip.
    var section: TabPane?
    /// A release on the content can show the tab in a pane.
    var canShowInPane: Bool
    /// A release below the strip can move the tab to a new window.
    var canTear: Bool
  }

  /// Follows the pointer. The tab swaps with a neighbour once it is dragged past half that
  /// neighbour's width; below the strip it stops swapping and reports where it is to the tracker.
  /// - Parameters:
  ///   - pointer: Where the pointer is.
  ///   - tab: The dragged tab.
  ///   - group: The tabs it can swap with, including itself.
  ///   - widthOf: A tab's width.
  ///   - drops: Where the tab can land outside the strip.
  /// - Returns: The neighbour to swap with.
  mutating func follow(
    _ pointer: Pointer, tab: TabItemState, group: [TabItemState],
    widthOf: (TabItemState) -> CGFloat, drops: Drops
  ) -> String? {
    let delta = pointer.translation.width - shift
    let isBelow = pointer.translation.height > Self.tearDistance
    var neighbour: String?
    if !isBelow, let index = group.firstIndex(where: { $0.id == tab.id }) {
      if index + 1 < group.count, TabStrip.canSwap(tab, with: group[index + 1], forward: true),
        case let step = widthOf(group[index + 1]) + TabMetrics.spacing, delta > step / 2
      {
        neighbour = group[index + 1].id
        shift += step
      } else if index > 0, TabStrip.canSwap(tab, with: group[index - 1], forward: false),
        case let step = widthOf(group[index - 1]) + TabMetrics.spacing, delta < -step / 2
      {
        neighbour = group[index - 1].id
        shift -= step
      }
    }
    offset = pointer.translation.width - shift
    lift = pointer.translation.height
    drops.tracker?.update(
      id: tab.id, pane: tab.pane, location: isBelow ? pointer.location : nil,
      section: drops.section)
    let dropsInPane =
      drops.canShowInPane && (drops.tracker?.target != nil || drops.tracker?.tileTarget != nil)
    let canLeave = drops.canTear && tab.isClosable && tab.canMoveToNewWindow
    isTearing = canLeave && isBelow && !dropsInPane
    return neighbour
  }
}

/// What releasing a dragged tab does.
enum TabDragRelease: Equatable {
  case show(TabPane)
  case newWindow
  case stay

  /// A release onto a pane the content offers shows the tab there, onto the other section moves
  /// it there, and well below the strip elsewhere moves it to a new window.
  /// - Parameters:
  ///   - target: The pane the content offers under the pointer.
  ///   - isTearing: The tab is torn off the strip.
  ///   - canShowInPane: The window can show a tab in a pane.
  ///   - isSplit: The window is split.
  ///   - pane: The tab's pane.
  ///   - isOverOtherSection: The pointer is over the other pane's strip section.
  init(
    target: TabPane?, isTearing: Bool, canShowInPane: Bool, isSplit: Bool, pane: TabPane?,
    isOverOtherSection: Bool
  ) {
    if canShowInPane, let target {
      self = .show(target)
    } else if canShowInPane, isSplit, let pane, isOverOtherSection {
      self = .show(pane.other)
    } else {
      self = isTearing ? .newWindow : .stay
    }
  }
}

#if os(macOS)
  /// What a double-click on the titlebar does, from the user's Desktop & Dock setting.
  enum TitlebarDoubleClick {
    @MainActor static func perform() {
      perform(
        on: NSApp.keyWindow ?? NSApp.mainWindow,
        setting: UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick"))
    }

    @MainActor static func perform(on window: NSWindow?, setting: String?) {
      guard let window else { return }
      switch setting {
      case "Minimize": window.performMiniaturize(nil)
      case "None": break
      default: window.performZoom(nil)
      }
    }
  }
#endif

/// Whether tabs are scrolled out of view at either end.
struct TabOverflow: Equatable {
  var leading = false
  var trailing = false
}

/// Width shared by the native scroll masks.
enum TabOverflowFade {
  static let width: CGFloat = 28
}

// MARK: - TabStripControls

/// New Tab, the tab overview menu and the tabs' issue: after the tabs in a strip of their own, or
/// beside the titlebar's trailing items when the strip sits in the titlebar.
public struct TabStripControls {
  let state: TabsState
  let actions: TabActions
  #if os(iOS)
    var showsTabSwitcher = false
    var usesMoreMenu = false
    var session: ConversationToolbarItems?
  #endif

  /// Creates the controls.
  /// - Parameters:
  ///   - state: The window's tabs.
  ///   - actions: What the tabs do.
  public init(state: TabsState, actions: TabActions) {
    self.state = state
    self.actions = actions
  }

  /// Creates the overview, launcher and layout controls.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = TabStripButtons()
    view.show(self, in: context)
    return view
  }

  /// Refreshes menu commands without closing an open overview or pane editor.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? TabStripButtons)?.show(self, in: context)
  }

  #if os(iOS)
    init(menuFor tabs: TabStripContent, session: ConversationToolbarItems?) {
      self.init(state: tabs.state, actions: tabs.actions)
      usesMoreMenu = true
      self.session = session
    }

    init(switcherFor tabs: TabStripContent) {
      self.init(state: tabs.state, actions: tabs.actions)
      showsTabSwitcher = true
    }

    func additionalActions(in context: NativeViewContext) -> [TabMenuEntry] {
      var items: [TabMenuEntry] = []
      if let entries = actions.newTabEntries(
        store: context.settingsDefaults, locale: context.locale)
      {
        items.append(.submenu("Open Tab", entries(), symbol: "plus.rectangle"))
      }
      if let reopen = actions.reopenTab, !state.recentlyClosed.isEmpty {
        let recent: [TabMenuEntry] = state.recentlyClosed.prefix(8).map { tab in
          .action(
            .init(
              title: tab.displayTitle, symbol: tab.kind.systemImage,
              identifier: "reopen-tab-\(tab.id)"
            ) { reopen(tab.id) })
        }
        items.append(.submenu("Recently Closed", recent, symbol: "clock.arrow.circlepath"))
      }
      return items
    }
  #endif

  var arranger: PaneArrangerButton? {
    if let apply = actions.arrangePanes, let layout = state.paneLayout, let id = state.selectedID {
      return PaneArrangerButton(
        layout: layout, focused: id,
        title: { id in state.tabs.first { $0.id == id }?.displayTitle ?? id },
        select: actions.select, apply: apply, split: actions.splitPane,
        available: state.tabs.filter { !layout.keys.contains($0.id) },
        insert: actions.movePane, hide: actions.hidePane,
        closeTab: closeFocusedTab)
    }
    return nil
  }

  private var closeFocusedTab: ((String) -> Void)? {
    guard state.tabs.first(where: { $0.id == state.selectedID })?.isClosable == true else {
      return nil
    }
    return { id in actions.close(id) }
  }
}

private final class TabStripButtons: NativeLayoutView {
  private let overview = TabOverviewAnchor()
  private let arrangement = PaneArrangementAnchor()
  #if os(macOS)
    private let buttons = MacTabStripControls.Controls()
  #else
    private let buttons = MobileTabStripControls()
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(buttons)
    addSubview(overview)
    addSubview(arrangement)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    buttons.contentSizeThatFits(width: limit.width, height: limit.height)
  }

  override func arrange(in rect: CGRect) {
    let size = preferredSize(in: .init(rect.size))
    buttons.place(
      in: CGRect(
        x: rect.minX, y: rect.midY - size.height / 2, width: rect.width, height: size.height))
  }

  func show(_ model: TabStripControls, in context: NativeViewContext) {
    overview.show(state: model.state, actions: model.actions, in: context)
    let source = model.arranger
    arrangement.show(source, in: context)
    let open: () -> Void = { [weak overview] in overview?.open() }
    let arrange: (() -> Void)? = source.map { _ in { [weak arrangement] in arrangement?.open() } }
    let old = intrinsicContentSize
    #if os(macOS)
      let entries = model.actions.newTabEntries(
        store: context.settingsDefaults, locale: context.locale)
      let menu = MacTabOverviewMenu(state: model.state, actions: model.actions, showAll: open)
      buttons.show(.init(overview: menu, entries: entries, arrange: arrange), in: context)
    #else
      buttons.show(model, in: context, open: open, arrange: arrange)
    #endif
    if old != intrinsicContentSize { invalidateMeasurement() }
  }
}

// MARK: - TabStripSection

/// One pane's tabs (or the window's, when it is not split): the pinned ones, then the others,
/// which scroll once they reach their minimum width.
struct TabStripSection {
  let tabs: [TabItemState]
  let numberedPanes: [TabItemState]
  /// The tab the pane shows.
  let activeID: String?
  /// The pane has focus, so its tab shows as selected rather than merely shown.
  let isFocused: Bool
  let isSplit: Bool
  let isInTitlebar: Bool
  let actions: TabActions
  let drag: TabDrag?
  let dragChanged:
    (TabDrag.Pointer, TabItemState, [TabItemState], (TabItemState) -> CGFloat) -> Void
  let dragEnded: (CGPoint, TabItemState) -> Void
  let moveDroppedTab: (String, String) -> Bool

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    #if os(macOS)
      MacTabStripSection(section: self, origin: .zero).makeView(in: context)
    #else
      MobileTabStripSection(section: self).makeView(in: context)
    #endif
  }
}

/// Each pane has a fixed pinned rail and a scrolling rail. Labels and status never change their slots.
struct TabStripSectionLayout: Equatable {
  let pinnedCount: Int
  let rightToLeft: Bool
  let dividerWidth: CGFloat

  struct Frames {
    let pinned: CGRect
    let divider: CGRect
    let scrolling: CGRect
  }

  func frames(in bounds: CGRect) -> Frames {
    let gap = Theme.Spacing.extraSmall
    let pinnedWidth = TabMetrics.pinnedGroupWidth(count: pinnedCount)
    let leading = pinnedCount == 0 ? 0 : pinnedWidth + 2 * gap + dividerWidth
    func frame(_ start: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
      CGRect(
        x: rightToLeft ? bounds.maxX - start - width : bounds.minX + start,
        y: bounds.midY - height / 2, width: width, height: height)
    }
    return Frames(
      pinned: frame(0, pinnedWidth, TabMetrics.height),
      divider: frame(pinnedWidth + gap, dividerWidth, TabMetrics.height - 12),
      scrolling: frame(leading, max(0, bounds.width - leading - gap), bounds.height)
    )
  }
}

// MARK: - TabStripSurface

#if os(macOS)
  private typealias TabSectionView = MacTabStripSectionView
#else
  private typealias TabSectionView = MobileTabStripSectionView
#endif

final class TabStripSurface: NativeLayoutView {
  private let background = ThemeBackdrop(.bar, in: .init())
  private let bottom = contentDivider()
  private let divider = contentDivider(vertical: true)
  private let leading = TabSectionView()
  private var trailing: TabSectionView?
  private var controls: NativeView?
  private let observation = NativeObservation()
  private var tracker: TabDragTracker?
  private var model: TabStrip?
  private var context = NativeViewContext()
  private var sectionFrames: [TabPane: CGRect] = [:]
  private var origins: [CGPoint] = []
  private var drag: TabDrag?

  override init(frame: CGRect) {
    super.init(frame: frame)
    for child in [background, bottom, divider, leading] as [NativeView] { addSubview(child) }
    identify("tab-strip")
    #if os(macOS)
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      setAccessibilityLabel("Tabs")
    #else
      accessibilityLabel = "Tabs"
      accessibilityContainerType = .semanticGroup
    #endif
    attachmentDidChange = { [weak self] attached in
      if !attached, self?.drag != nil {
        self?.tracker?.end()
        self?.drag = nil
      }
      self?.requestLayout()
    }
  }

  func show(_ next: TabStrip, in context: NativeViewContext) {
    let heightChanged = model?.isInTitlebar != next.isInTitlebar
    model = next
    self.context = context
    if tracker !== context.tabDragTracker {
      tracker = context.tabDragTracker
      observation.bind { [weak self] in
        self?.tracker?.dividerX
      } update: { [weak self] _ in
        self?.requestLayout()
      }
    }
    background.configure(.bar, in: context)
    bottom.isHidden = next.isInTitlebar
    background.isHidden = next.isInTitlebar
    if next.includesControls {
      let buttons = TabStripControls(state: next.state, actions: next.actions)
      if let controls {
        buttons.update(controls, in: context)
      } else {
        let view = buttons.makeView(in: context)
        controls = view
        addSubview(view)
      }
    } else {
      controls?.removeFromSuperview()
      controls = nil
    }
    if next.state.split != nil, trailing == nil {
      let view = TabSectionView()
      trailing = view
      addSubview(view)
    } else if next.state.split == nil {
      trailing?.removeFromSuperview()
      trailing = nil
      sectionFrames = [:]
    }
    divider.isHidden = trailing == nil
    if heightChanged { invalidateMeasurement() }
    refreshSections()
    requestLayout()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(
      width: limit.width ?? 0,
      height: model?.isInTitlebar == true ? TabMetrics.height : TabMetrics.stripHeight)
  }

  override func arrange(in rect: CGRect) {
    guard let model else { return }
    background.place(in: rect)
    bottom.place(in: CGRect(x: rect.minX, y: rect.maxY - 1, width: rect.width, height: 1))
    #if os(macOS)
      // Keep the first and last tab inside the rounded ends of the toolbar group.
      let inset = model.isInTitlebar ? Theme.Spacing.extraSmall : Theme.Spacing.small
    #else
      let inset = model.isInTitlebar ? 0 : Theme.Spacing.small
    #endif
    var region = rect.insetBy(dx: min(inset, rect.width / 2), dy: 0)
    let spacing = Theme.Spacing.extraSmall
    if let controls {
      let width = controls.contentSizeThatFits(width: region.width).width
      let left = context.isRightToLeft ? region.minX : region.maxX - width
      controls.place(in: CGRect(x: left, y: region.minY, width: width, height: region.height))
      region.size.width = max(0, region.width - width - spacing)
      if context.isRightToLeft { region.origin.x += width + spacing }
    }
    if let trailing, let split = model.state.split {
      let frame = CGRect(
        x: tabCoordinates.minX + region.minX, y: tabCoordinates.minY, width: region.width,
        height: region.height)
      let first = TabStrip.leadingSectionWidth(
        sections: frame, dividerX: tracker?.dividerX, fraction: split.fraction)
      let edge = region.minX + first + spacing
      leading.place(in: CGRect(x: region.minX, y: region.minY, width: first, height: region.height))
      divider.place(
        in: CGRect(
          x: edge, y: region.midY - TabMetrics.height / 2 + 4, width: 1,
          height: TabMetrics.height - 8))
      let left = edge + spacing + 1
      trailing.place(
        in: CGRect(
          x: left, y: region.minY, width: max(0, region.maxX - left), height: region.height))
      sectionFrames = [.leading: leading.tabCoordinates, .trailing: trailing.tabCoordinates]
    } else {
      leading.place(in: region)
    }
    #if os(macOS)
      if origins != sectionOrigins { refreshSections() }
    #endif
  }

  private var sectionOrigins: [CGPoint] {
    [leading, trailing].compactMap { $0?.tabCoordinates.origin }
  }

  private func refreshSections() {
    origins = sectionOrigins
    show(leading, pane: trailing == nil ? nil : .leading)
    if let trailing { show(trailing, pane: .trailing) }
  }

  private func show(_ view: TabSectionView, pane: TabPane?) {
    guard let model else { return }
    let state = model.state
    let split = state.split
    let actions = model.actions
    let section = TabStripSection(
      tabs: pane.map { state.tabs(in: $0) } ?? state.tabs, numberedPanes: state.numberedPanes,
      activeID: pane.flatMap { split?.activeID($0) } ?? state.selectedID,
      isFocused: pane == nil || split?.focused == pane, isSplit: split != nil,
      isInTitlebar: model.isInTitlebar, actions: actions, drag: drag,
      dragChanged: { [weak self] pointer, tab, group, widthOf in
        self?.dragChanged(pointer, tab: tab, group: group, widthOf: widthOf)
      },
      dragEnded: { [weak self] in self?.dragEnded(at: $0, tab: $1) },
      moveDroppedTab: { state.reorder($0, onto: $1, using: actions) })
    view.identify(pane.map { "tab-section-\($0.rawValue)" } ?? "tab-section")
    let title = pane.map { "\($0.label) pane tabs" } ?? "Tabs"
    #if os(macOS)
      view.setAccessibilityElement(true)
      view.setAccessibilityRole(.group)
      view.setAccessibilityLabel(title)
      view.update(section, origin: view.tabCoordinates.origin, environment: context)
    #else
      view.accessibilityLabel = title
      view.accessibilityContainerType = .semanticGroup
      view.update(section, environment: context)
    #endif
  }

  /// Live reorder and, below the strip, a preview of the content's drop targets.
  private func dragChanged(
    _ pointer: TabDrag.Pointer, tab: TabItemState, group: [TabItemState],
    widthOf: (TabItemState) -> CGFloat
  ) {
    guard let model else { return }
    var current = drag ?? TabDrag(id: tab.id)
    let neighbour = current.follow(
      pointer, tab: tab,
      group: group, widthOf: widthOf,
      drops: TabDrag.Drops(
        tracker: tracker, section: otherSection(under: pointer.location, for: tab),
        canShowInPane: model.actions.showInPane != nil,
        canTear: model.actions.moveToNewWindow != nil))
    drag = current
    if let neighbour { move(tab.id, besides: neighbour) }
    refreshSections()
  }

  private func dragEnded(at location: CGPoint, tab: TabItemState) {
    guard let model else { return }
    let release = TabDragRelease(
      target: tracker?.target, isTearing: drag?.isTearing == true,
      canShowInPane: model.actions.showInPane != nil, isSplit: model.state.split != nil,
      pane: tab.pane,
      isOverOtherSection: otherSection(under: location, for: tab) != nil)
    let drop = tracker?.tileTarget
    let overTile =
      tracker?.tileLayout != nil && tracker?.contentFrame.contains(location) == true
    tracker?.end()
    drag = nil
    refreshSections()
    if overTile {
      if let drop { _ = drop.perform(tab.id, actions: model.actions) }
      return
    }
    switch release {
    case .show(let pane): model.actions.showInPane?(tab.id, pane)
    case .newWindow: model.actions.moveToNewWindow?(tab.id)
    case .stay: break
    }
  }

  /// The other pane, while the pointer is over its section of a split strip.
  private func otherSection(under location: CGPoint, for tab: TabItemState) -> TabPane? {
    guard let model else { return nil }
    guard model.state.split != nil, model.actions.showInPane != nil, let other = tab.pane?.other,
      sectionFrames[other]?.contains(location) == true
    else { return nil }
    return other
  }

  private func move(_ id: String, besides neighbour: String) {
    guard let model else { return }
    guard let target = model.state.tabs.firstIndex(where: { $0.id == neighbour }) else { return }
    model.actions.move(id, target)
  }
}
