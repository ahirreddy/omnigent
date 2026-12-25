public import CoreGraphics
import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Window tab strip with pinned tabs, scrolling tabs, and optional trailing controls.
public struct TabStrip {
  let state: TabsState
  let actions: TabActions
  let isInTitlebar: Bool
  let includesControls: Bool

  /// Creates the window's tab strip.
  public init(
    state: TabsState, actions: TabActions, isInTitlebar: Bool = false, includesControls: Bool = true
  ) {
    (self.state, self.actions, self.isInTitlebar, self.includesControls) = (
      state, actions, isInTitlebar, includesControls
    )
  }

  /// Creates the pinned and scrolling tab sections.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = TabStripSurface(frame: .zero)
    view.show(self, in: context)
    return view
  }

  /// Applies the latest selection and status to the existing tab buttons.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? TabStripSurface)?.show(self, in: context)
  }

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
    let even = min(TabMetrics.maxWidth, max(TabMetrics.minWidth, share))
    guard includesSelected, count > 1, even < TabMetrics.selectedWidth else { return (even, even) }
    let selected = min(TabMetrics.selectedWidth, max(TabMetrics.minWidth, available))
    let other = min(
      TabMetrics.maxWidth,
      max(TabMetrics.minWidth, ((available - gaps - selected) / CGFloat(count - 1)).rounded(.down)))
    return (selected, other)
  }

  static func leadingSectionWidth(sections: CGRect, dividerX: CGFloat?, fraction: Double) -> CGFloat
  {
    let room = sections.width - (Theme.Spacing.extraSmall * 2 + 1)
    let minimum = TabMetrics.sectionMinWidth
    guard room > minimum * 2 else { return max(0, room / 2).rounded(.down) }
    let wanted =
      dividerX.map { $0 - sections.minX - Theme.Spacing.extraSmall }
      ?? sections.width * fraction - Theme.Spacing.extraSmall
    return min(max(wanted, minimum), room - minimum).rounded(.down)
  }

  static func canSwap(_ tab: TabItemState, with neighbour: TabItemState, forward: Bool) -> Bool {
    guard !forward, neighbour.leadsGroup, !tab.leadsGroup, let group = tab.groupID else {
      return true
    }
    return neighbour.groupID != group
  }
}

struct TabDrag: Equatable {
  static let tearDistance: CGFloat = 56
  let id: String
  var shift: CGFloat = 0
  var offset: CGFloat = 0
  var lift: CGFloat = 0
  var isTearing = false

  struct Pointer {
    var translation: CGSize
    var location: CGPoint
  }

  struct Drops {
    var tracker: TabDragTracker?
    var section: TabPane?
    var canShowInPane: Bool
    var canTear: Bool
  }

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
        (neighbour, shift) = (group[index + 1].id, shift + step)
      } else if index > 0, TabStrip.canSwap(tab, with: group[index - 1], forward: false),
        case let step = widthOf(group[index - 1]) + TabMetrics.spacing, delta < -step / 2
      {
        (neighbour, shift) = (group[index - 1].id, shift - step)
      }
    }
    (offset, lift) = (pointer.translation.width - shift, pointer.translation.height)
    drops.tracker?.update(
      id: tab.id, pane: tab.pane, location: isBelow ? pointer.location : nil, section: drops.section
    )
    let dropsInPane =
      drops.canShowInPane && (drops.tracker?.target != nil || drops.tracker?.tileTarget != nil)
    isTearing = drops.canTear && tab.isClosable && tab.canMoveToNewWindow && isBelow && !dropsInPane
    return neighbour
  }
}

enum TabDragRelease: Equatable {
  case show(TabPane)
  case newWindow, stay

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

struct TabOverflow: Equatable {
  var leading = false
  var trailing = false
}

enum TabOverflowFade { static let width: CGFloat = 28 }

/// New Tab, tab overview menu, and pane arrangement controls.
public struct TabStripControls {
  let state: TabsState
  let actions: TabActions
  #if os(iOS)
    var showsTabSwitcher = false
    var usesMoreMenu = false
    var session: ConversationToolbarItems?
  #endif

  /// Creates the strip's trailing controls.
  public init(state: TabsState, actions: TabActions) { (self.state, self.actions) = (state, actions) }

  /// Creates the overview, launcher, and layout controls.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = TabStripButtons(frame: .zero)
    view.show(self, in: context)
    return view
  }

  /// Refreshes menu commands without closing an open overview or pane editor.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? TabStripButtons)?.show(self, in: context)
  }

  var arranger: PaneArrangerButton? {
    guard let apply = actions.arrangePanes, let layout = state.paneLayout, let id = state.selectedID
    else { return nil }
    var closeFocused: ((String) -> Void)?
    if state.tabs.first(where: { $0.id == state.selectedID })?.isClosable == true {
      closeFocused = { id in actions.close(id) }
    }
    return PaneArrangerButton(
      layout: layout, focused: id,
      title: { id in state.tabs.first { $0.id == id }?.displayTitle ?? id },
      select: actions.select, apply: apply, split: actions.splitPane,
      available: state.tabs.filter { !layout.keys.contains($0.id) },
      insert: actions.movePane, hide: actions.hidePane, closeTab: closeFocused)
  }

  #if os(iOS)
    init(menuFor tabs: TabStripContent, session: ConversationToolbarItems?) {
      self.init(state: tabs.state, actions: tabs.actions)
      (usesMoreMenu, self.session) = (true, session)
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
}

private final class TabStripButtons: NativeLayoutView {
  private let overview = TabOverviewAnchor(frame: .zero)
  private let arrangement = PaneArrangementAnchor(frame: .zero)
  #if os(macOS)
    private let buttons = MacTabStripControls.Controls(frame: .zero)
  #else
    private let buttons = MobileTabStripControls(frame: .zero)
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    for child in [buttons, overview, arrangement] as [NativeView] { addSubview(child) }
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
    let open: @MainActor () -> Void = { @MainActor [weak overview] in overview?.open() }
    var arrange: (@MainActor () -> Void)?
    if source != nil { arrange = { @MainActor [weak arrangement] in arrangement?.open() } }
    let old = intrinsicContentSize
    #if os(macOS)
      let entries = model.actions.newTabEntries(
        store: context.settingsDefaults, locale: context.locale)
      let menu = TabOverviewMenu(state: model.state, actions: model.actions, showAll: open)
      buttons.show(.init(overview: menu, entries: entries, arrange: arrange), in: context)
    #else
      buttons.show(model, in: context, open: open, arrange: arrange)
    #endif
    if old != intrinsicContentSize { invalidateMeasurement() }
  }
}

struct TabStripSection {
  let tabs: [TabItemState]
  let numberedPanes: [TabItemState]
  let activeID: String?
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
    let view = TabStripSectionContainer(frame: .zero)
    view.update(self, origin: .zero, environment: context)
    return view
  }
}

final class TabStripSectionContainer: NativeLayoutView {
  #if os(macOS)
    private typealias Rail = MacTabScrollViewport
  #else
    private typealias Rail = MobileTabStripList
    private let scope = UUID()
  #endif
  private struct Placement: Equatable {
    let pinnedCount: Int
    let rightToLeft: Bool
    let dividerWidth: CGFloat
  }
  private let scrolling = makeRail(pinned: false)
  private var pinned: Rail?
  private let divider = NativeRule(.vertical)
  private var placement: Placement?

  private static func makeRail(pinned: Bool) -> Rail {
    #if os(macOS)
      Rail(pinned: pinned)
    #else
      Rail()
    #endif
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    divider.isHidden = true
    divider.setInteractionEnabled(false)
    addSubview(divider)
    addSubview(scrolling)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: limit.width ?? bounds.width, height: limit.height ?? TabMetrics.height)
  }

  func update(_ section: TabStripSection, origin: CGPoint, environment: NativeViewContext) {
    let pinnedTabs = section.tabs.filter(\.isPinned)
    let next = Placement(
      pinnedCount: pinnedTabs.count, rightToLeft: environment.isRightToLeft,
      dividerWidth: TabPlatform.tabDividerWidth(scale: environment.displayScale))
    if placement != next {
      placement = next
      setLayoutDirectionRTL(next.rightToLeft)
      divider.isHidden = pinnedTabs.isEmpty
      requestLayout()
    }
    let unpinnedTabs = pinnedTabs.isEmpty ? section.tabs : section.tabs.filter { !$0.isPinned }
    if pinnedTabs.isEmpty {
      pinned?.removeFromSuperview()
      pinned = nil
    } else {
      let rail = pinned ?? Self.makeRail(pinned: true)
      if pinned == nil {
        insert(rail, below: divider)
        pinned = rail
      }
      updateRail(
        rail, section: section, tabs: pinnedTabs, pinned: true, origin: origin,
        environment: environment)
    }
    updateRail(
      scrolling, section: section, tabs: unpinnedTabs, pinned: false, origin: origin,
      environment: environment)
  }

  private func updateRail(
    _ rail: Rail, section: TabStripSection, tabs: [TabItemState], pinned: Bool,
    origin: CGPoint, environment: NativeViewContext
  ) {
    #if os(macOS)
      rail.update(
        MacTabStripGroup(
          tabs: tabs, activeID: section.activeID, isFocused: section.isFocused,
          isSplit: section.isSplit, isInTitlebar: section.isInTitlebar,
          numberedPanes: section.numberedPanes, actions: section.actions, drag: section.drag,
          origin: origin, dragChanged: section.dragChanged, dragEnded: section.dragEnded,
          pinned: pinned),
        environment: environment)
    #else
      rail.update(
        .init(section: section, tabs: tabs, scope: scope, pinned: pinned), environment: environment)
    #endif
  }

  override func arrange(in rect: CGRect) {
    guard let placement else { return }
    let gap = Theme.Spacing.extraSmall
    let pinnedWidth = TabMetrics.pinnedGroupWidth(count: placement.pinnedCount)
    let leading = placement.pinnedCount == 0 ? 0 : pinnedWidth + 2 * gap + placement.dividerWidth
    let rtl = placement.rightToLeft
    if let pinned {
      pinned.place(in: rect.horizontalSlot(0, width: pinnedWidth, height: TabMetrics.height, rtl: rtl))
      divider.place(
        in: rect.horizontalSlot(
          pinnedWidth + gap, width: placement.dividerWidth, height: TabMetrics.height - 12, rtl: rtl)
      )
    }
    scrolling.place(
      in: rect.horizontalSlot(
        leading, width: max(0, rect.width - leading - gap), height: rect.height, rtl: rtl))
  }
}

final class TabStripSurface: NativeLayoutView {
  private let background = ThemeBackdrop(.bar, in: .init())
  private let bottom = contentDivider()
  private let divider = contentDivider(vertical: true)
  private let leading = TabStripSectionContainer(frame: .zero)
  private var trailing: TabStripSectionContainer?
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
    configureAccessibility(id: "tab-strip", label: "Tabs", role: .group, isElement: true)
    configureSemanticGroup()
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
    (model, self.context) = (next, context)
    if tracker !== context.tabDragTracker {
      tracker = context.tabDragTracker
      observation.bind { [weak self] in
        self?.tracker?.dividerX
      } update: { [weak self] _ in
        self?.requestLayout()
      }
    }
    background.configure(.bar, in: context)
    (bottom.isHidden, background.isHidden) = (next.isInTitlebar, next.isInTitlebar)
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
      let view = TabStripSectionContainer(frame: .zero)
      trailing = view
      addSubview(view)
    } else if next.state.split == nil {
      trailing?.removeFromSuperview()
      (trailing, sectionFrames) = (nil, [:])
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
    let inset = model.isInTitlebar ? TabPlatform.tabStripTitlebarInset : Theme.Spacing.small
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
    if TabPlatform.refreshesSectionOriginsOnArrange, origins != sectionOrigins { refreshSections() }
  }

  private var sectionOrigins: [CGPoint] {
    [leading, trailing].compactMap { $0?.tabCoordinates.origin }
  }

  private func refreshSections() {
    origins = sectionOrigins
    show(leading, pane: trailing == nil ? nil : .leading)
    if let trailing { show(trailing, pane: .trailing) }
  }

  private func show(_ view: TabStripSectionContainer, pane: TabPane?) {
    guard let model else { return }
    let (state, actions) = (model.state, model.actions)
    let split = state.split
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
    view.configureAccessibility(
      id: pane.map { "tab-section-\($0.rawValue)" } ?? "tab-section",
      label: pane.map { "\($0.label) pane tabs" } ?? "Tabs", role: .group, isElement: true)
    view.configureSemanticGroup()
    view.update(section, origin: view.tabCoordinates.origin, environment: context)
  }

  private func dragChanged(
    _ pointer: TabDrag.Pointer, tab: TabItemState, group: [TabItemState],
    widthOf: (TabItemState) -> CGFloat
  ) {
    guard let model else { return }
    var current = drag ?? TabDrag(id: tab.id)
    let neighbour = current.follow(
      pointer, tab: tab, group: group, widthOf: widthOf,
      drops: TabDrag.Drops(
        tracker: tracker, section: otherSection(under: pointer.location, for: tab),
        canShowInPane: model.actions.showInPane != nil,
        canTear: model.actions.moveToNewWindow != nil))
    drag = current
    if let neighbour, let target = model.state.tabs.firstIndex(where: { $0.id == neighbour }) {
      model.actions.move(tab.id, target)
    }
    refreshSections()
  }

  private func dragEnded(at location: CGPoint, tab: TabItemState) {
    guard let model else { return }
    let release = TabDragRelease(
      target: tracker?.target, isTearing: drag?.isTearing == true,
      canShowInPane: model.actions.showInPane != nil, isSplit: model.state.split != nil,
      pane: tab.pane, isOverOtherSection: otherSection(under: location, for: tab) != nil)
    let drop = tracker?.tileTarget
    let overTile = tracker?.tileLayout != nil && tracker?.contentFrame.contains(location) == true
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

  private func otherSection(under location: CGPoint, for tab: TabItemState) -> TabPane? {
    guard let model, model.state.split != nil, model.actions.showInPane != nil,
      let other = tab.pane?.other, sectionFrames[other]?.contains(location) == true
    else { return nil }
    return other
  }
}

#if os(macOS)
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

extension TabsState {
  @MainActor @discardableResult
  func reorder(_ source: String, onto target: String, using actions: TabActions) -> Bool {
    guard let index = overviewMoveIndex(for: source, onto: target) else { return false }
    actions.move(source, index)
    return true
  }

  func overviewMoveIndex(for id: String, onto targetID: String) -> Int? {
    guard id != targetID, let from = tabs.firstIndex(where: { $0.id == id }),
      let to = tabs.firstIndex(where: { $0.id == targetID })
    else { return nil }
    let (source, target) = (tabs[from], tabs[to])
    guard source.isPinned == target.isPinned, source.pane == target.pane else { return nil }
    if let group = source.groupID {
      if source.leadsGroup && target.groupID == group { return nil }
      if to < from && tabs[to..<from].contains(where: { $0.leadsGroup && $0.groupID == group }) {
        return nil
      }
    }
    return to
  }
}

/// Searchable tab overview collection presented as a sheet or page.
public struct TabOverviewSheet {
  private let state: TabsState
  private let actions: TabActions
  private let dismiss: @MainActor () -> Void

  /// Creates the searchable tab overview sheet.
  public init(state: TabsState, actions: TabActions, dismiss: @escaping @MainActor () -> Void) {
    (self.state, self.actions) = (state, actions)
    self.dismiss = dismiss
  }

  /// Creates the searchable tab collection.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let slot = NativeSlot(frame: .zero)
    update(slot, in: context)
    return slot
  }

  /// Updates the collection while preserving its search and selection.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    #if os(macOS)
      (view as? NativeSlot)?.mount(
        MacTabOverviewCollection(state: state, actions: actions, dismiss: dismiss), in: context)
    #else
      (view as? NativeSlot)?.mount(
        TabGridOverview(state: state, actions: actions, dismiss: dismiss), in: context)
    #endif
  }

  static func detail(_ tab: TabItemState) -> String {
    let pane = tab.paneNumber.map { "Pane \($0)" } ?? tab.pane.map { "\($0.label) pane" }
    return [pane, tab.status.label, tab.subtitle ?? tab.kind.label].compactMap(\.self).joined(
      separator: " \u{00B7} ")
  }

  func move(from source: IndexSet, to destination: Int) {
    if let move = Self.move(from: source, to: destination, visible: state.tabs, in: state.tabs) {
      actions.move(move.id, move.index)
    }
  }

  static func move(
    from source: IndexSet, to destination: Int, visible: [TabItemState], in tabs: [TabItemState]
  ) -> (id: String, index: Int)? {
    guard let first = source.first, visible.indices.contains(first) else { return nil }
    let moved = visible[first]
    let others = tabs.map(\.id).filter { $0 != moved.id }
    let index: Int
    if destination < visible.count {
      guard visible[destination].id != moved.id else { return nil }
      index = others.firstIndex(of: visible[destination].id) ?? others.count
    } else if let last = visible.last(where: { $0.id != moved.id }),
      let position = others.firstIndex(of: last.id)
    {
      index = position + 1
    } else {
      index = others.count
    }
    return (moved.id, index)
  }
}

/// Tab-count toolbar button for widths without a visible tab strip.
public struct TabSwitcherButton {
  private let state: TabsState
  private let actions: TabActions

  /// Creates the tab switcher button.
  public init(state: TabsState, actions: TabActions) { (self.state, self.actions) = (state, actions) }

  /// Creates a button that opens this window's tab overview.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let anchor = TabOverviewAnchor(frame: .zero)
    let button = ContentAction(label, symbol: symbol, iconOnly: true, in: context) {
      [weak anchor] in anchor?.open()
    }
    button.addSubview(anchor)
    button.identify("tab-switcher")
    button.explain("Show all tabs")
    anchor.show(state: state, actions: actions, in: context)
    return button
  }

  /// Refreshes the count and overview actions.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    guard let button = view as? ContentAction else { return }
    view.subviews.compactMap { $0 as? TabOverviewAnchor }.first?.show(
      state: state, actions: actions, in: context)
    button.isEnabled = context.isEnabled
    button.setPresentation(symbol: symbol)
    button.configureAccessibility(label: label)
  }

  private var label: String { "Tabs (\(state.tabs.count))" }
  private var symbol: String { Self.symbol(count: state.tabs.count) }
  static func symbol(count: Int) -> String {
    (1...50).contains(count) ? "\(count).square" : "square.on.square"
  }
}

/// Opens a window's tab overview above its tabs.
@MainActor
public final class TabOverviewPresenter {
  /// Shows the overview; set by the owning window.
  public var open: (@MainActor () -> Void)?
  /// Creates a tab overview presenter.
  public init() {}
}

extension NativeViewContext {
  /// Window tab overview presenter, or `nil` to present locally from a switcher button.
  public var tabOverviewPresenter: TabOverviewPresenter? {
    get { self[TabOverviewPresenterOption.self] }
    set { self[TabOverviewPresenterOption.self] = newValue }
  }
  private enum TabOverviewPresenterOption: NativeContextKey {
    static let defaultValue: TabOverviewPresenter? = nil
  }
}

/// Window-owned presentation anchor that keeps the tab overview open when tabs close.
public struct TabOverviewPresentation {
  let isPresented: NativeValue<Bool>
  let state: TabsState
  let actions: TabActions

  /// Binds presentation to the window's state and current tab commands.
  public init(isPresented: NativeValue<Bool>, state: TabsState, actions: TabActions) {
    (self.isPresented, self.state, self.actions) = (isPresented, state, actions)
  }

  /// Creates a zero-size anchor for the presentation window.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let anchor = TabOverviewAnchor(frame: .zero)
    anchor.show(self, in: context)
    return anchor
  }

  /// Refreshes an open overview and follows the presentation binding.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? TabOverviewAnchor)?.show(self, in: context)
  }
}

final class TabOverviewAnchor: NativeSlot {
  private let observation = NativeObservation()
  private let local = NativeValue<Bool>.local(false)
  private var presenter: TabOverviewPresenter?
  private var platformFallback: AnyObject?

  func show(state: TabsState, actions: TabActions, in context: NativeViewContext) {
    presenter = context.tabOverviewPresenter
    show(.init(isPresented: local, state: state, actions: actions), in: context)
  }

  func open() { if let open = presenter?.open { open() } else { local.value = true } }

  func show(_ model: TabOverviewPresentation, in context: NativeViewContext) {
    observation.bind {
      model.isPresented.value
    } update: { [weak self] presented in
      guard let self else { return }
      guard presented else {
        content = nil
        return
      }
      let dismiss: @MainActor () -> Void = { model.isPresented.value = false }
      #if os(macOS)
        let overview = MacTabOverviewCollection(
          state: model.state, actions: model.actions, dismiss: dismiss)
        mount(
          MacAttachedPanel(
            make: { _ in MacTabOverviewPanel() },
            update: { $0.overview.show(overview, environment: $1) }, dismissed: dismiss),
          in: context)
      #else
        let fallback = (platformFallback as? TabPreviewCapture) ?? TabPreviewCapture()
        platformFallback = fallback
        mount(
          MobileTabOverviewPresentation(
            overview: TabGridOverview(state: model.state, actions: model.actions, dismiss: dismiss),
            fallback: fallback),
          in: context)
      #endif
    }
  }
}

nonisolated struct TabOverviewQuery {
  private let tokens: [[Character]]
  init(_ query: String) {
    tokens = query.split(whereSeparator: \.isWhitespace).map { QuickPickField.fold(String($0)) }
  }
  var isEmpty: Bool { tokens.isEmpty }
  func matches(_ fields: [QuickPickField]) -> Bool {
    tokens.allSatisfy { token in fields.contains { $0.match(token) != nil } }
  }
  static func fields(for tab: TabItemState) -> [QuickPickField] {
    [tab.displayTitle, tab.subtitle, tab.link?.absoluteString, tab.kind.label]
      .compactMap(\.self).map { QuickPickField($0, weight: 1, strategy: .fuzzy) }
  }
}

struct TabOverviewSearchIndex {
  private var tabs: [TabItemState] = []
  private var fields: [[QuickPickField]] = []

  mutating func replaceTabs(_ tabs: [TabItemState]) { (self.tabs, fields) = (tabs, []) }

  mutating func matches(_ text: String) -> [TabItemState] {
    let query = TabOverviewQuery(text)
    guard !query.isEmpty else { return tabs }
    if fields.count != tabs.count { fields = tabs.map(TabOverviewQuery.fields) }
    return tabs.indices.compactMap { query.matches(fields[$0]) ? tabs[$0] : nil }
  }
}

/// Grid layout metrics for the mobile tab overview.
nonisolated public enum TabGridLayout {
  /// Space around the grid and between its cards.
  public static let spacing: CGFloat = 16
  /// Minimum card width before dropping a column.
  public static let minimumCardWidth: CGFloat = 240
  /// Maximum card width before centering the grid.
  public static let maximumCardWidth: CGFloat = 400
  /// Allowed column count range.
  public static let columnRange: ClosedRange<Int> = 2...4

  /// Returns the column count (2 to 4) for a grid of `width` points.
  public static func columns(width: CGFloat) -> Int {
    let fitting = Int(((width - spacing) / (minimumCardWidth + spacing)).rounded(.down))
    return min(columnRange.upperBound, max(columnRange.lowerBound, fitting))
  }

  /// Returns each card's width in a grid of `width` points, capped at ``maximumCardWidth``.
  public static func cardWidth(width: CGFloat) -> CGFloat {
    let count = CGFloat(columns(width: width))
    return max(0, min(maximumCardWidth, (width - spacing * (count + 1)) / count))
  }
}
