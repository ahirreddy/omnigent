import CoreGraphics
import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif
struct TabStrip {
  let (state, actions): (TabsState, TabActions)
  var isInTitlebar = false
  var includesControls = true
  func makeView(in context: NativeViewContext = .init()) -> NativeView { TabStripSurface().tabWith { $0.show(self, in: context) } }
  func update(_ view: NativeView, in context: NativeViewContext) { (view as? TabStripSurface)?.show(self, in: context) }
  static func widths(available: CGFloat, count: Int, includesSelected: Bool, compact: Bool = false) -> (selected: CGFloat, other: CGFloat) {
    guard count > 0, available > 0 else { return (TabMetrics.maxWidth, TabMetrics.maxWidth) }
    let gaps = TabMetrics.spacing * CGFloat(count - 1)
    let share = ((available - gaps) / CGFloat(count)).rounded(.down)
    if compact {
      let wid = min(available, TabMetrics.maxWidth, max(TabMetrics.compactMinWidth, share))
      return (wid, wid)
    }
    let even = min(TabMetrics.maxWidth, max(TabMetrics.minWidth, share))
    guard includesSelected, count > 1, even < TabMetrics.selectedWidth else { return (even, even) }
    let sel = min(TabMetrics.selectedWidth, max(TabMetrics.minWidth, available))
    let rest = ((available - gaps - sel) / CGFloat(count - 1)).rounded(.down)
    return (sel, min(TabMetrics.maxWidth, max(TabMetrics.minWidth, rest)))
  }
  static func leadingSectionWidth(sections: CGRect, dividerX _: CGFloat?, fraction _: Double) -> CGFloat {
    let room = max(0, sections.width - Space.extraSmall * 2 - 1)
    return (room / 2).rounded(.down)
  }
  static func canSwap(_ tab: TabItemState, with other: TabItemState, forward: Bool) -> Bool {
    guard !forward, other.leadsGroup, !tab.leadsGroup, let grp = tab.groupID else { return true }
    return other.groupID != grp
  }
}
struct TabDrag: Equatable {
  static let tearDistance: CGFloat = 56
  let id: String
  var shift: CGFloat = 0
  var offset: CGFloat = 0
  var lift: CGFloat = 0
  var isTearing = false
  struct Pointer { var (translation, location): (CGSize, CGPoint) }
  struct Drops {
    var tracker: TabDragTracker?
    var section: TabPane?
    var (canShowInPane, canTear): (Bool, Bool)
  }
  mutating func follow(_ ptr: Pointer, tab: TabItemState, group: [TabItemState], widthOf: (TabItemState) -> CGFloat, drops: Drops) -> String? {
    let (delta, below) = (ptr.translation.width - shift, ptr.translation.height > Self.tearDistance)
    var next: String?
    if !below, let idx = group.firstIndex(where: { $0.id == tab.id }) {
      let (fwd, nbr) = (delta > 0, delta > 0 ? idx + 1 : idx - 1)
      if group.indices.contains(nbr), TabStrip.canSwap(tab, with: group[nbr], forward: fwd),
        case let step = widthOf(group[nbr]) + TabMetrics.spacing, abs(delta) > step / 2 {
        (next, shift) = (group[nbr].id, shift + (fwd ? step : -step))
      }
    }
    (offset, lift) = (ptr.translation.width - shift, ptr.translation.height)
    drops.tracker?.update(id: tab.id, pane: tab.pane, location: below ? ptr.location : nil, section: drops.section)
    let hasDrop = drops.tracker?.target != nil || drops.tracker?.tileTarget != nil
    isTearing = drops.canTear && tab.isClosable && tab.canMoveToNewWindow && below && !(drops.canShowInPane && hasDrop)
    return next
  }
}
enum TabDragRelease: Equatable {
  case show(TabPane), newWindow, stay
  init(target: TabPane?, isTearing: Bool, canShowInPane: Bool, isSplit: Bool, pane: TabPane?, isOverOtherSection: Bool) {
    if canShowInPane, let dst = target ?? (isSplit && isOverOtherSection ? pane?.other : nil) { self = .show(dst) }
    else { self = isTearing ? .newWindow : .stay }
  }
}
struct TabStripControls {
  let (state, actions): (TabsState, TabActions)
  #if os(macOS)
    var terminalSplit: TerminalSplitControls?
  #else
    var (showsTabSwitcher, usesMoreMenu) = (false, false)
    var session: ConversationToolbarItems?
  #endif
  init(state: TabsState, actions: TabActions) { (self.state, self.actions) = (state, actions) }
  func makeView(in context: NativeViewContext = .init()) -> NativeView { TabStripButtons().tabWith { $0.show(self, in: context) } }
  func update(_ view: NativeView, in context: NativeViewContext) { (view as? TabStripButtons)?.show(self, in: context) }
  func paneButton(arrange: (@MainActor () -> Void)?, loc: Locale) -> (symbol: String, label: String, help: String, id: String, run: @MainActor () -> Void)? {
    if let arrange { return ("rectangle.3.group", loc.loc("Layout"), loc.loc("Arrange Panes"), "arrange-panes", arrange) }
    guard let toggle = actions.toggleSplit else { return nil }
    let title = loc.loc(state.split == nil ? "Show Split View" : "Hide Split View")
    return ("rectangle.split.2x1", title, title, "tab-toggle-split", toggle)
  }
  #if os(macOS)
    func hasSplitMenu(arrange: (@MainActor () -> Void)?) -> Bool {
      actions.toggleSplit != nil || (actions.splitPane != nil && state.selectedID != nil)
        || arrange != nil || terminalSplit != nil
    }
    func splitMenuEntries(arrange: (@MainActor () -> Void)?, locale loc: Locale, isEnabled: Bool) -> [TabMenuEntry] {
      var entries: [TabMenuEntry] = []
      if let toggle = actions.toggleSplit {
        let title = loc.loc(state.split == nil ? "Show Split View" : "Hide Split View")
        entries.append(.item(title, symbol: "rectangle.split.2x1", id: "tab-toggle-split", run: toggle))
      }
      if let splitPane = actions.splitPane, let selectedID = state.selectedID {
        entries.append(.item(loc.loc("Split Tab Right"), symbol: "rectangle.split.2x1", id: "tab-split-right") { splitPane(selectedID, .columns) })
        entries.append(.item(loc.loc("Split Tab Down"), symbol: "rectangle.split.1x2", id: "tab-split-down") { splitPane(selectedID, .rows) })
      }
      if state.split != nil, let selected = state.selected, let other = selected.pane?.other, let showInPane = actions.showInPane {
        entries.append(.item(loc.loc("Move Tab to \(other.label) Pane"), symbol: "arrow.left.arrow.right", id: "tab-move-other-pane") { showInPane(selected.id, other) })
      }
      if let arrange {
        entries.append(.item(loc.loc("Arrange Panes\u{2026}"), symbol: "rectangle.3.group", id: "arrange-panes", run: arrange))
      }
      if let term = terminalSplit {
        if !entries.isEmpty { entries.append(.divider) }
        let canSplit = isEnabled && !term.isBusy && !term.shells.isEmpty
        func terminalSplitEntry(_ title: String, symbol: String, axis: TerminalSplitAxis, id: String) -> TabMenuEntry {
          guard canSplit else { return .item(title, symbol: symbol, id: id, enabled: false) {} }
          if term.shells.count == 1, let shell = term.shells.first {
            return .item(title, symbol: symbol, id: id) { term.split(axis, shell) }
          }
          let choices = term.shells.enumerated().map { index, shell in
            TabMenuEntry.item(index == 0 ? "\(shell) (default)" : shell) { term.split(axis, shell) }
          }
          return .submenu(title, choices, symbol: symbol, identifier: id)
        }
        entries.append(terminalSplitEntry(loc.loc("Split Terminal Right"), symbol: "rectangle.split.2x1", axis: .columns, id: "terminal-split-right"))
        entries.append(terminalSplitEntry(loc.loc("Split Terminal Down"), symbol: "rectangle.split.1x2", axis: .rows, id: "terminal-split-down"))
        if let focused = term.panes.state?.focused, focused != .agent {
          entries.append(.item(loc.loc("Close Terminal Pane"), symbol: "xmark.rectangle", id: "terminal-close-pane", enabled: isEnabled) { term.close(focused) })
        }
      }
      return entries
    }
  #endif
  var arranger: PaneArrangerButton? {
    guard let apply = actions.arrangePanes, let lay = state.paneLayout, let id = state.selectedID else { return nil }
    return PaneArrangerButton(
      layout: lay, focused: id, title: { key in state.tabs.first { $0.id == key }?.displayTitle ?? key }, select: actions.select, apply: apply,
      split: actions.splitPane, available: state.tabs.filter { !lay.keys.contains($0.id) }, insert: actions.movePane, hide: actions.hidePane,
      closeTab: state.selected?.isClosable == true ? { actions.close($0) } : nil)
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
    func additionalActions(in ctx: TabCtx) -> [TabMenuEntry] {
      var list: [TabMenuEntry] = []
      if let entries = actions.newTabEntries(store: ctx.settingsDefaults, locale: ctx.locale) { list.append(.submenu("Open Tab", entries(), symbol: "plus.rectangle")) }
      if let reopen = actions.reopenTab, !state.recentlyClosed.isEmpty {
        let recent = state.recentlyClosed.prefix(8).map { tab in
          TabMenuEntry.action(.init(title: tab.displayTitle, symbol: tab.kind.systemImage, identifier: "reopen-tab-\(tab.id)") { reopen(tab.id) })
        }
        list.append(.submenu("Recently Closed", recent, symbol: "clock.arrow.circlepath"))
      }
      return list
    }
  #endif
}
private final class TabStripButtons: NativeLayoutView {
  private let (overview, arrangement, buttons) = (TabOverviewAnchor(), PaneArrangementAnchor(), TabStripControlsRail())
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubviews([buttons, overview, arrangement])
  }
  override func preferredSize(in lim: ControlSizeLimit) -> CGSize { buttons.contentSizeThatFits(width: lim.width, height: lim.height) }
  override func arrange(in rect: CGRect) {
    let hgt = preferredSize(in: .init(rect.size)).height
    buttons.place(x: rect.minX, y: rect.midY - hgt / 2, width: rect.width, height: hgt)
  }
  func show(_ model: TabStripControls, in ctx: TabCtx) {
    overview.show(state: model.state, actions: model.actions, in: ctx)
    let src = model.arranger
    arrangement.show(src, in: ctx)
    let old = intrinsicContentSize
    let arrange: (@MainActor () -> Void)? = src == nil ? nil : { @MainActor [weak arrangement] in
      _ = arrangement?.open()
    }
    buttons.show(model, in: ctx, open: { [weak overview] in overview?.open() }, arrange: arrange)
    if old != intrinsicContentSize { invalidateMeasurement() }
  }
}
struct TabStripSection {
  let (tabs, numberedPanes): ([TabItemState], [TabItemState])
  let activeID: String?
  let (isFocused, isSplit, isInTitlebar, actions, drag): (Bool, Bool, Bool, TabActions, TabDrag?)
  let dragChanged: (TabDrag.Pointer, TabItemState, [TabItemState], (TabItemState) -> CGFloat) -> Void
  let dragEnded: (CGPoint, TabItemState) -> Void
  let moveDroppedTab: (String, String) -> Bool
  func makeView(in ctx: TabCtx = .init()) -> NativeView { TabStripSectionContainer().tabWith { $0.update(self, origin: .zero, env: ctx) } }
  func tabHighlight(_ tab: TabItemState) -> (sel: Bool, shown: Bool) {
    let sel = tab.id == activeID && isFocused
    return (sel, !sel && (tab.id == activeID || tab.paneNumber != nil))
  }
  func contextMenu(for tab: TabItemState, right: Bool) -> TabContextMenu {
    .init(tab: tab, actions: actions, canCloseToRight: right, isSplit: isSplit, numberedPanes: numberedPanes)
  }
}
struct TabStripGroup {
  let (section, tabs, pinned): (TabStripSection, [TabItemState], Bool)
  var origin = CGPoint.zero
  var scope = UUID()
  var hasSplit: Bool { section.isSplit || section.numberedPanes.count > 1 }
}
final class TabStripSectionContainer: NativeLayoutView {
  private let (scrolling, divider, scope) = (TabStripRail(pinned: false), NativeRule(.vertical), UUID())
  private var pinned: TabStripRail?
  private var (pinnedCount, rtl, dividerWidth): (Int, Bool, CGFloat) = (-1, false, 1)
  override init(frame: CGRect) {
    super.init(frame: frame)
    divider.isHidden = true
    divider.setInteractionEnabled(false)
    addSubviews([divider, scrolling])
  }
  override func preferredSize(in lim: ControlSizeLimit) -> CGSize { CGSize(width: lim.width ?? bounds.width, height: lim.height ?? TabMetrics.height) }
  func update(_ sec: TabStripSection, origin: CGPoint, env: TabCtx) {
    let (pinTabs, nextDiv): ([TabItemState], CGFloat) = (sec.tabs.filter(\.isPinned), platformValue(mac: 1, ios: 1 / max(1, env.displayScale)))
    if pinnedCount != pinTabs.count || rtl != env.isRightToLeft || dividerWidth != nextDiv {
      (pinnedCount, rtl, dividerWidth, divider.isHidden) = (pinTabs.count, env.isRightToLeft, nextDiv, pinTabs.isEmpty)
      tabSetRTL(rtl)
      requestLayout()
    }
    let rest = pinTabs.isEmpty ? sec.tabs : sec.tabs.filter { !$0.isPinned }
    if pinTabs.isEmpty { detachView(&pinned) } else {
      let rail = pinned ?? TabStripRail(pinned: true).tabWith { insert($0, below: divider) }
      pinned = rail
      rail.update(.init(section: sec, tabs: pinTabs, pinned: true, origin: origin, scope: scope), env: env)
    }
    scrolling.update(.init(section: sec, tabs: rest, pinned: false, origin: origin, scope: scope), env: env)
  }
  override func arrange(in rect: CGRect) {
    guard pinnedCount >= 0 else { return }
    let (gap, pinW) = (Space.extraSmall, TabMetrics.pinnedGroupWidth(count: pinnedCount))
    let lead = pinnedCount == 0 ? 0 : pinW + 2 * gap + dividerWidth
    if let pinned {
      pinned.place(in: rect.horizontalSlot(0, pinW, TabMetrics.height, rtl: rtl))
      divider.place(in: rect.horizontalSlot(pinW + gap, dividerWidth, TabMetrics.height - 12, rtl: rtl))
    }
    scrolling.place(in: rect.horizontalSlot(lead, max(0, rect.width - lead - gap), rect.height, rtl: rtl))
  }
}
final class TabStripSurface: NativeLayoutView {
  private let (barBg, bottom, divider, leading, obs) = (ThemeBackdrop(.bar, in: .init()), contentDivider(), contentDivider(vertical: true), TabStripSectionContainer(), NativeObservation())
  private var (trailing, controls, tracker, model, drag): (TabStripSectionContainer?, NativeView?, TabDragTracker?, TabStrip?, TabDrag?) = (nil, nil, nil, nil, nil)
  private var (sectionFrames, origins, ctx) = ([TabPane: CGRect](), [CGPoint](), TabCtx())
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubviews([barBg, bottom, divider, leading])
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
  func show(_ next: TabStrip, in ctx: TabCtx) {
    let hgtChg = model?.isInTitlebar != next.isInTitlebar
    (model, self.ctx) = (next, ctx)
    if tracker !== ctx.tabDragTracker {
      tracker = ctx.tabDragTracker
      obs.bind({ [weak self] in self?.tracker?.dividerX }) { [weak self] _ in self?.requestLayout() }
    }
    barBg.configure(.bar, in: ctx)
    (bottom.isHidden, barBg.isHidden) = (next.isInTitlebar, next.isInTitlebar)
    if next.includesControls {
      let btns = TabStripControls(state: next.state, actions: next.actions)
      if let controls { btns.update(controls, in: ctx) } else { _ = ensure(&controls) { btns.makeView(in: ctx) } }
    } else { detachView(&controls) }
    if next.state.split != nil { _ = ensure(&trailing) { TabStripSectionContainer() } }
    else {
      detachView(&trailing)
      sectionFrames = [:]
    }
    divider.isHidden = trailing == nil
    if hgtChg { invalidateMeasurement() }
    refreshSections()
    requestLayout()
  }
  override func preferredSize(in lim: ControlSizeLimit) -> CGSize {
    CGSize(width: lim.width ?? 0, height: model?.isInTitlebar == true ? TabMetrics.height : TabMetrics.stripHeight)
  }
  override func arrange(in rect: CGRect) {
    guard let model else { return }
    barBg.place(in: rect)
    bottom.place(x: rect.minX, y: rect.maxY - 1, width: rect.width, height: 1)
    let (ins, gap) = (model.isInTitlebar ? platformValue(mac: Space.extraSmall, ios: 0) : Space.small, Space.extraSmall)
    var reg = rect.insetBy(dx: min(ins, rect.width / 2), dy: 0)
    if let controls {
      let wid = controls.contentSizeThatFits(width: reg.width).width
      controls.place(x: ctx.isRightToLeft ? reg.minX : reg.maxX - wid, y: reg.minY, width: wid, height: reg.height)
      reg.size.width = max(0, reg.width - wid - gap)
      if ctx.isRightToLeft { reg.origin.x += wid + gap }
    }
    if let trailing, let split = model.state.split {
      let box = CGRect(x: tabCoordinates.minX + reg.minX, y: tabCoordinates.minY, width: reg.width, height: reg.height)
      let first = TabStrip.leadingSectionWidth(sections: box, dividerX: tracker?.dividerX, fraction: split.fraction)
      let (edge, left) = (reg.minX + first + gap, reg.minX + first + 2 * gap + 1)
      leading.place(x: reg.minX, y: reg.minY, width: first, height: reg.height)
      divider.place(x: edge, y: reg.midY - TabMetrics.height / 2 + 4, width: 1, height: TabMetrics.height - 8)
      trailing.place(x: left, y: reg.minY, width: reg.maxX - left, height: reg.height)
      sectionFrames = [.leading: leading.tabCoordinates, .trailing: trailing.tabCoordinates]
    } else { leading.place(in: reg) }
    if platformValue(mac: true, ios: false), origins != [leading, trailing].compactMap({ $0?.tabCoordinates.origin }) { refreshSections() }
  }
  private func refreshSections() {
    origins = [leading, trailing].compactMap { $0?.tabCoordinates.origin }
    show(leading, pane: trailing == nil ? nil : .leading)
    if let trailing { show(trailing, pane: .trailing) }
  }
  private func show(_ view: TabStripSectionContainer, pane: TabPane?) {
    guard let model else { return }
    let (state, acts, split) = (model.state, model.actions, model.state.split)
    let sec = TabStripSection(
      tabs: pane.map { state.tabs(in: $0) } ?? state.tabs, numberedPanes: state.numberedPanes,
      activeID: pane.flatMap { split?.activeID($0) } ?? state.selectedID, isFocused: pane == nil || split?.focused == pane,
      isSplit: split != nil, isInTitlebar: model.isInTitlebar, actions: acts, drag: drag,
      dragChanged: { [weak self] ptr, tab, grp, wid in self?.dragChanged(ptr, tab, grp, wid) },
      dragEnded: { [weak self] in self?.dragEnded(at: $0, tab: $1) }, moveDroppedTab: { state.tabReorder($0, onto: $1, using: acts) })
    view.configureAccessibility(id: pane.map { "tab-section-\($0.rawValue)" } ?? "tab-section", label: pane.map { "\($0.label) pane tabs" } ?? "Tabs", role: .group, isElement: true)
    view.configureSemanticGroup()
    view.update(sec, origin: view.tabCoordinates.origin, env: ctx)
  }
  private func dragChanged(_ ptr: TabDrag.Pointer, _ tab: TabItemState, _ group: [TabItemState], _ widthOf: (TabItemState) -> CGFloat) {
    guard let model else { return }
    var cur = drag ?? TabDrag(id: tab.id)
    let drops = TabDrag.Drops(tracker: tracker, section: otherSection(under: ptr.location, for: tab), canShowInPane: model.actions.showInPane != nil, canTear: model.actions.moveToNewWindow != nil)
    let next = cur.follow(ptr, tab: tab, group: group, widthOf: widthOf, drops: drops)
    drag = cur
    if let next, let dst = model.state.tabs.firstIndex(where: { $0.id == next }) { model.actions.move(tab.id, dst) }
    refreshSections()
  }
  private func dragEnded(at loc: CGPoint, tab: TabItemState) {
    guard let model else { return }
    let rel = TabDragRelease(target: tracker?.target, isTearing: drag?.isTearing == true, canShowInPane: model.actions.showInPane != nil, isSplit: model.state.split != nil, pane: tab.pane, isOverOtherSection: otherSection(under: loc, for: tab) != nil)
    let (drop, overTile) = (tracker?.tileTarget, tracker?.tileLayout != nil && tracker?.contentFrame.contains(loc) == true)
    tracker?.end()
    drag = nil
    refreshSections()
    if overTile {
      if let drop { _ = drop.perform(tab.id, actions: model.actions) }
      return
    }
    switch rel {
    case .show(let pane): model.actions.showInPane?(tab.id, pane)
    case .newWindow: model.actions.moveToNewWindow?(tab.id)
    case .stay: break
    }
  }
  private func otherSection(under loc: CGPoint, for tab: TabItemState) -> TabPane? {
    guard let model, model.state.split != nil, model.actions.showInPane != nil, let other = tab.pane?.other, sectionFrames[other]?.contains(loc) == true else { return nil }
    return other
  }
}
extension TabsState {
  @MainActor @discardableResult func tabReorder(_ src: String, onto dst: String, using acts: TabActions) -> Bool {
    guard let idx = overviewMoveIndex(for: src, onto: dst) else { return false }
    acts.move(src, idx)
    return true
  }
  func overviewMoveIndex(for id: String, onto dstID: String) -> Int? {
    guard id != dstID, let from = tabs.firstIndex(where: { $0.id == id }), let to = tabs.firstIndex(where: { $0.id == dstID }) else { return nil }
    let (src, dst) = (tabs[from], tabs[to])
    guard src.isPinned == dst.isPinned, src.pane == dst.pane else { return nil }
    if let grp = src.groupID, (src.leadsGroup && dst.groupID == grp) || (to < from && tabs[to..<from].contains { $0.leadsGroup && $0.groupID == grp }) { return nil }
    return to
  }
}
struct TabOverviewSheet {
  let (state, actions, dismiss): (TabsState, TabActions, @MainActor () -> Void)
  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    #if os(macOS)
      MacOverviewSheetContent().tabWith { update($0, in: context) }
    #else
      NativeSlot().tabWith { update($0, in: context) }
    #endif
  }
  func update(_ view: NativeView, in context: NativeViewContext) {
    #if os(macOS)
      (view as? MacOverviewSheetContent)?.show(state: state, actions: actions, dismiss: dismiss, env: context)
    #else
      (view as? NativeSlot)?.mount(TabGridOverview(state: state, actions: actions, dismiss: dismiss), in: context)
    #endif
  }
  static func detail(_ tab: TabItemState) -> String {
    tabJoin([tab.paneNumber.map { "Pane \($0)" } ?? tab.pane.map { "\($0.label) pane" }, tab.status.label, tab.subtitle ?? tab.kind.label], sep: " · ")
  }
  static func move(from src: IndexSet, to dst: Int, visible: [TabItemState], in tabs: [TabItemState]) -> (id: String, index: Int)? {
    guard let first = src.first, visible.indices.contains(first) else { return nil }
    let (moved, others) = (visible[first], tabs.map(\.id).filter { $0 != visible[first].id })
    if dst < visible.count {
      guard visible[dst].id != moved.id else { return nil }
      return (moved.id, others.firstIndex(of: visible[dst].id) ?? others.count)
    }
    return (moved.id, visible.last { $0.id != moved.id }.flatMap { others.firstIndex(of: $0.id) }.map { $0 + 1 } ?? others.count)
  }
}
/// Tab-count toolbar button for widths without a visible tab strip.
public struct TabSwitcherButton {
  private let (state, actions): (TabsState, TabActions)
  /// Creates the tab switcher button.
  public init(state: TabsState, actions: TabActions) { (self.state, self.actions) = (state, actions) }
  /// Creates a button that opens this window's tab overview.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let anchor = TabOverviewAnchor().tabWith { $0.show(state: state, actions: actions, in: context) }
    return ContentAction(label, symbol: symbol, iconOnly: true, in: context) { [weak anchor] in anchor?.open() }.tabWith {
      $0.addSubview(anchor)
      $0.identify("tab-switcher")
      $0.explain("Show all tabs")
    }
  }
  /// Refreshes the count and overview actions.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    guard let btn = view as? ContentAction else { return }
    view.subviews.compactMap { $0 as? TabOverviewAnchor }.first?.show(state: state, actions: actions, in: context)
    btn.isEnabled = context.isEnabled
    btn.setPresentation(symbol: symbol)
    btn.configureAccessibility(label: label)
  }
  private var label: String { "Tabs (\(state.tabs.count))" }
  private var symbol: String { (1...50).contains(state.tabs.count) ? "\(state.tabs.count).square" : "square.on.square" }
}
/// Opens a window's tab overview above its tabs.
@MainActor public final class TabOverviewPresenter {
  /// Shows the overview; set by the owning window.
  public var open: (@MainActor () -> Void)?
  /// Creates a tab overview presenter.
  public init() {}
}
extension NativeViewContext {
  private enum OverviewTag {}
  /// Window tab overview presenter, or `nil` to present locally from a switcher button.
  public var tabOverviewPresenter: TabOverviewPresenter? {
    get { self[NilContextKey<OverviewTag, TabOverviewPresenter>.self] }
    set { self[NilContextKey<OverviewTag, TabOverviewPresenter>.self] = newValue }
  }
}
/// Window-owned presentation anchor that keeps the tab overview open when tabs close.
public struct TabOverviewPresentation {
  let (isPresented, state, actions): (NativeValue<Bool>, TabsState, TabActions)
  /// Binds presentation to the window's state and current tab commands.
  public init(isPresented: NativeValue<Bool>, state: TabsState, actions: TabActions) { (self.isPresented, self.state, self.actions) = (isPresented, state, actions) }
  /// Creates a zero-size anchor for the presentation window.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView { TabOverviewAnchor().tabWith { $0.show(self, in: context) } }
  /// Refreshes an open overview and follows the presentation binding.
  public func update(_ view: NativeView, in context: NativeViewContext) { (view as? TabOverviewAnchor)?.show(self, in: context) }
}
final class TabOverviewAnchor: NativeSlot {
  private let (obs, local) = (NativeObservation(), NativeValue<Bool>.local(false))
  private var presenter: TabOverviewPresenter?
  #if os(iOS)
    var (fallback, capture, overview, grid): (TabPreviewCapture?, TabPreviewCapture?, TabGridOverview?, MobileTabOverviewController?) = (nil, nil, nil, nil)
    var (env, scheduled): (TabCtx, Bool) = (.init(), false)
    override init(frame: CGRect) {
      super.init(frame: frame)
      (isUserInteractionEnabled, accessibilityElementsHidden) = (false, true)
      attachmentDidChange = { [weak self] attached in if attached { self?.scheduleGrid() } }
    }
    isolated deinit { stopOverview() }
  #endif
  func show(state: TabsState, actions: TabActions, in ctx: TabCtx) {
    presenter = ctx.tabOverviewPresenter
    show(.init(isPresented: local, state: state, actions: actions), in: ctx)
  }
  func open() { if let open = presenter?.open { open() } else { local.value = true } }
  func show(_ model: TabOverviewPresentation, in ctx: TabCtx) {
    obs.bind(key: 0, { model.isPresented.value }) { [weak self] presented in
      guard let self else { return }
      if presented { presentOverview(model.state, model.actions, { model.isPresented.value = false }, ctx) } else { stopOverview() }
    }
  }
}
struct TabOverviewSearchIndex {
  private var (tabs, fields) = ([TabItemState](), [[QuickPickField]]())
  private(set) var (query, matches) = ("", [TabItemState]())
  @discardableResult mutating func setTabs(_ next: [TabItemState]) -> Bool {
    guard tabs != next else { return false }
    (tabs, fields) = (next, [])
    refilter()
    return true
  }
  @discardableResult mutating func setQuery(_ next: String) -> Bool {
    guard query != next else { return false }
    query = next
    refilter()
    return true
  }
  private mutating func refilter() {
    let tokens = query.split(whereSeparator: \.isWhitespace).map { QuickPickField.fold(String($0)) }
    guard !tokens.isEmpty else {
      matches = tabs
      return
    }
    if fields.count != tabs.count {
      fields = tabs.map { tab in
        [tab.displayTitle, tab.subtitle, tab.link?.absoluteString, tab.kind.label].compactMap(\.self).map { QuickPickField($0, weight: 1, strategy: .fuzzy) }
      }
    }
    matches = tabs.indices.compactMap { idx in tokens.allSatisfy { tok in fields[idx].contains { $0.match(tok) != nil } } ? tabs[idx] : nil }
  }
}
nonisolated enum TabGridLayout {
  static let (spacing, minimumCardWidth, maximumCardWidth): (CGFloat, CGFloat, CGFloat) = (16, 240, 400)
  static let columnRange: ClosedRange<Int> = 2...4
  static func columns(width: CGFloat) -> Int {
    min(columnRange.upperBound, max(columnRange.lowerBound, Int(((width - spacing) / (minimumCardWidth + spacing)).rounded(.down))))
  }
  static func cardWidth(width: CGFloat) -> CGFloat {
    let cnt = CGFloat(columns(width: width))
    return max(0, min(maximumCardWidth, (width - spacing * (cnt + 1)) / cnt))
  }
}
