import CoreGraphics
import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The window's tab strip: pinned tabs on the left, scrolling tabs, and optional trailing controls.
public struct TabStrip {
  let state: TabsState
  let actions: TabActions
  let isInTitlebar: Bool
  let includesControls: Bool

  /// Creates the window's tab strip.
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
    let view = TabStripSurface(frame: .zero)
    view.show(self, in: context)
    return view
  }

  /// Applies the latest selection and status to the existing tab buttons.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? TabStripSurface)?.show(self, in: context)
  }

  /// Returns the selected and background tab widths for `count` unpinned tabs in `available` points.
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
    let selected = min(TabMetrics.selectedWidth, max(TabMetrics.minWidth, available))
    let other = clamp(((available - gaps - selected) / CGFloat(count - 1)).rounded(.down))
    return (selected, other)
  }

  private static func clamp(_ width: CGFloat) -> CGFloat {
    min(TabMetrics.maxWidth, max(TabMetrics.minWidth, width))
  }

  /// Returns the leading split strip section width aligned to `dividerX` or `fraction`.
  static func leadingSectionWidth(sections: CGRect, dividerX: CGFloat?, fraction: Double)
    -> CGFloat
  {
    let gap = Theme.Spacing.extraSmall * 2 + 1
    let room = sections.width - gap
    let minimum = TabMetrics.sectionMinWidth
    guard room > minimum * 2 else { return max(0, room / 2).rounded(.down) }
    let wanted =
      dividerX.map { $0 - sections.minX - Theme.Spacing.extraSmall }
      ?? sections.width * fraction - Theme.Spacing.extraSmall
    return min(max(wanted, minimum), room - minimum).rounded(.down)
  }

  /// Returns whether a dragged tab may swap past `neighbour` without passing its group leader.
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

  /// Pointer drag offset and global position.
  struct Pointer {
    var translation: CGSize
    var location: CGPoint
  }

  /// Drop targets outside the strip.
  struct Drops {
    var tracker: TabDragTracker?
    var section: TabPane?
    var canShowInPane: Bool
    var canTear: Bool
  }

  /// Updates drag state and returns a neighbour tab ID to swap with, if crossed.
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

  /// Resolves the drop outcome from target pane, strip section, and tear-off state.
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

/// New Tab, the tab overview menu, and the tabs' issue indicator.
public struct TabStripControls {
  let state: TabsState
  let actions: TabActions
  #if os(iOS)
    var showsTabSwitcher = false
    var usesMoreMenu = false
    var session: ConversationToolbarItems?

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

  /// Creates the strip's trailing controls.
  public init(state: TabsState, actions: TabActions) {
    self.state = state
    self.actions = actions
  }

  /// Creates the overview, launcher and layout controls.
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
    return PaneArrangerButton(
      layout: layout, focused: id,
      title: { id in state.tabs.first { $0.id == id }?.displayTitle ?? id },
      select: actions.select, apply: apply, split: actions.splitPane,
      available: state.tabs.filter { !layout.keys.contains($0.id) },
      insert: actions.movePane, hide: actions.hidePane, closeTab: closeFocusedTab)
  }

  private var closeFocusedTab: ((String) -> Void)? {
    guard state.tabs.first(where: { $0.id == state.selectedID })?.isClosable == true else {
      return nil
    }
    return { id in actions.close(id) }
  }
}

private final class TabStripButtons: NativeLayoutView {
  private let overview = TabOverviewAnchor(frame: .zero)
  private let arrangement = PaneArrangementAnchor(frame: .zero)
  #if os(macOS)
    private let buttons = MacTabStripControls.Controls()
  #else
    private let buttons = MobileTabStripControls(frame: .zero)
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
    let open: @MainActor () -> Void = { @MainActor [weak overview] in overview?.open() }
    let arrange: (@MainActor () -> Void)? =
      source == nil ? nil : { @MainActor [weak arrangement] in arrangement?.open() }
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

// MARK: - TabStripSection

/// One pane's tabs (or the window's, when unsplit): pinned tabs followed by scrolling tabs.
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

/// Each pane has a fixed pinned rail and a scrolling rail.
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

/// Hosts one pane's pinned rail, separator rule, and scrolling tab rail across macOS and iOS.
final class TabStripSectionContainer: NativeLayoutView {
  #if os(macOS)
    private let scrolling = MacTabScrollViewport(pinned: false)
    private var pinned: MacTabScrollViewport?
  #else
    private let scope = UUID()
    private let scrolling = MobileTabStripList()
    private var pinned: MobileTabStripList?
  #endif
  private let divider = NativeRule(.vertical)
  private var placement: TabStripSectionLayout?

  override init(frame: CGRect) {
    super.init(frame: frame)
    divider.isHidden = true
    divider.disableTouchInteraction()
    addSubview(divider)
    addSubview(scrolling)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: limit.width ?? bounds.width, height: limit.height ?? TabMetrics.height)
  }

  func update(_ section: TabStripSection, origin: CGPoint, environment: NativeViewContext) {
    let pinnedTabs = section.tabs.filter(\.isPinned)
    let next = TabStripSectionLayout(
      pinnedCount: pinnedTabs.count, rightToLeft: environment.isRightToLeft,
      dividerWidth: TabPlatform.tabDividerWidth(scale: environment.displayScale))
    if placement != next {
      placement = next
      setLayoutDirectionRTL(next.rightToLeft)
      divider.isHidden = pinnedTabs.isEmpty
      requestLayout()
    }
    let unpinnedTabs = pinnedTabs.isEmpty ? section.tabs : section.tabs.filter { !$0.isPinned }
    updateRails(
      section, pinnedTabs: pinnedTabs, unpinnedTabs: unpinnedTabs, origin: origin,
      environment: environment)
  }

  private func updateRails(
    _ section: TabStripSection, pinnedTabs: [TabItemState], unpinnedTabs: [TabItemState],
    origin: CGPoint, environment: NativeViewContext
  ) {
    #if os(macOS)
      func group(_ tabs: [TabItemState], pinned: Bool) -> MacTabStripGroup {
        MacTabStripGroup(
          tabs: tabs, activeID: section.activeID, isFocused: section.isFocused,
          isSplit: section.isSplit, isInTitlebar: section.isInTitlebar,
          numberedPanes: section.numberedPanes, actions: section.actions, drag: section.drag,
          origin: origin, dragChanged: section.dragChanged, dragEnded: section.dragEnded,
          pinned: pinned)
      }
      if pinnedTabs.isEmpty {
        pinned?.removeFromSuperview()
        pinned = nil
      } else {
        let viewport = pinned ?? MacTabScrollViewport(pinned: true)
        if pinned == nil {
          addSubview(viewport, positioned: .below, relativeTo: scrolling)
          pinned = viewport
        }
        viewport.update(group(pinnedTabs, pinned: true), environment: environment)
      }
      scrolling.update(group(unpinnedTabs, pinned: false), environment: environment)
    #else
      if pinnedTabs.isEmpty {
        pinned?.removeFromSuperview()
        pinned = nil
      } else {
        let list = pinned ?? MobileTabStripList()
        if pinned == nil {
          insertSubview(list, belowSubview: divider)
          pinned = list
        }
        list.update(
          .init(section: section, tabs: pinnedTabs, scope: scope, pinned: true),
          environment: environment)
      }
      scrolling.update(
        .init(section: section, tabs: unpinnedTabs, scope: scope, pinned: false),
        environment: environment)
    #endif
  }

  override func arrange(in rect: CGRect) {
    guard let frames = placement?.frames(in: rect) else { return }
    if let pinned {
      pinned.place(in: frames.pinned)
      divider.place(in: frames.divider)
    }
    scrolling.place(in: frames.scrolling)
  }
}

// MARK: - TabStripSurface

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
    setSemanticGroup()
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
      let view = TabStripSectionContainer(frame: .zero)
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
    // Keep the first and last tab inside the rounded ends of the macOS toolbar group.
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

  private func show(_ view: TabStripSectionContainer, pane: TabPane?) {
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
    let title = pane.map { "\($0.label) pane tabs" } ?? "Tabs"
    view.configureAccessibility(
      id: pane.map { "tab-section-\($0.rawValue)" } ?? "tab-section", label: title, role: .group,
      isElement: true)
    view.setSemanticGroup()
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
    if let neighbour { move(tab.id, besides: neighbour) }
    refreshSections()
  }

  private func dragEnded(at location: CGPoint, tab: TabItemState) {
    guard let model else { return }
    let release = TabDragRelease(
      target: tracker?.target, isTearing: drag?.isTearing == true,
      canShowInPane: model.actions.showInPane != nil, isSplit: model.state.split != nil,
      pane: tab.pane, isOverOtherSection: otherSection(under: location, for: tab) != nil)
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

  private func otherSection(under location: CGPoint, for tab: TabItemState) -> TabPane? {
    guard let model, model.state.split != nil, model.actions.showInPane != nil,
      let other = tab.pane?.other, sectionFrames[other]?.contains(location) == true
    else { return nil }
    return other
  }

  private func move(_ id: String, besides neighbour: String) {
    guard let model, let target = model.state.tabs.firstIndex(where: { $0.id == neighbour })
    else { return }
    model.actions.move(id, target)
  }
}
