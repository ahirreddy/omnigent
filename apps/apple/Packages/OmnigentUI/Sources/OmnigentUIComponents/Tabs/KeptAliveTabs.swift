public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

extension NativeViewContext {
  /// The view belongs to a tab that stays built while another tab shows (``KeptAliveTabs``):
  /// it takes no input, publishes no commands or toolbar and leaves its transcript as it was.
  public var isTabContentHidden: Bool {
    get { self[IsTabContentHiddenOption.self] }
    set { self[IsTabContentHiddenOption.self] = newValue }
  }

  private enum IsTabContentHiddenOption: NativeContextKey {
    static let defaultValue: Bool = false
  }
}

/// Where a kept tab goes: out of sight, over the whole content, or in one pane of a split.
nonisolated enum KeptTabPlace: Hashable, Sendable {
  /// Built, and not on screen.
  case hidden
  /// The only tab on screen.
  case whole
  /// One of two tabs side by side; the focused pane's tab publishes commands and toolbar.
  case pane(TabPane, isFocused: Bool)
  case tile(String, isFocused: Bool)

  /// The pane the tab shows in, when the content is split.
  var pane: TabPane? {
    if case .pane(let pane, _) = self { return pane }
    return nil
  }

  /// Whether the tab is the quiet one of two on screen.
  var isUnfocusedPane: Bool {
    if case .tile(_, isFocused: false) = self { return true }
    if case .pane(_, isFocused: false) = self { return true }
    return false
  }
}

/// Keeps native content and its scroll position mounted while tabs change panes or hide.
/// The update callback receives one transition to hidden so it can pause subscriptions.
/// Further changes are delivered together when the tab becomes visible again.
public struct KeptAliveTabs<Item: Identifiable> {
  let items: [Item]
  let place: (Item) -> KeptTabPlace
  let fraction: Double
  let hinge: CGRect?
  let layout: PaneLayout<String>?
  let updateContent: (NativeView, Item, NativeViewContext) -> Void
  let content: (Item, NativeViewContext) -> NativeView

  /// Creates a tab container with retained, updateable content.
  public init(
    _ items: [Item], shownID: Item.ID,
    updateContent: @escaping (NativeView, Item, NativeViewContext) -> Void = { _, _, _ in },
    content: @escaping (Item, NativeViewContext) -> NativeView
  ) {
    self.init(
      items, fraction: 0.5, hinge: nil, place: { $0.id == shownID ? .whole : .hidden },
      updateContent: updateContent, content: content)
  }

  /// Creates tabs whose content is fixed when first mounted.
  public init(
    _ items: [Item], shownID: Item.ID, content: @escaping (Item) -> NativeView
  ) {
    self.init(items, shownID: shownID) { item, _ in content(item) }
  }

  init(
    _ items: [Item], fraction: Double, hinge: CGRect?, layout: PaneLayout<String>? = nil,
    place: @escaping (Item) -> KeptTabPlace,
    updateContent: @escaping (NativeView, Item, NativeViewContext) -> Void = { _, _, _ in },
    content: @escaping (Item, NativeViewContext) -> NativeView
  ) {
    self.items = items
    self.fraction = fraction
    self.hinge = hinge
    self.layout = layout
    self.place = place
    self.updateContent = updateContent
    self.content = content
  }

  /// Builds the container, deferring child construction until the column has a size.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = KeptTabsSurface<Item>()
    view.show(self, in: context)
    return view
  }

  /// Updates visible tabs and reports visibility changes without remounting them.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? KeptTabsSurface<Item>)?.show(self, in: context)
  }
}

/// The slot follows its column. A hidden conversation keeps its last visible viewport.
private final class KeptTabSlot: NativeLayoutView {
  private(set) var content: NativeView?
  private(set) var active = false
  private var lastVisibleSize: CGSize?
  private var lastVisibleWidth: LayoutWidth?
  private var deliveredWidth: LayoutWidth?

  func prepare(_ place: KeptTabPlace, in parent: NativeViewContext) -> NativeViewContext? {
    let hidden = parent.isTabContentHidden || place == .hidden
    let width = hidden ? lastVisibleWidth ?? parent.layoutWidth : parent.layoutWidth
    guard content == nil || !hidden || !isHidden || deliveredWidth != width else { return nil }
    deliveredWidth = width
    let wasActive = active
    active = !hidden && parent.isActiveTabPane && !place.isUnfocusedPane
    if isHidden != hidden {
      isHidden = hidden
      #if os(iOS)
        accessibilityElementsHidden = hidden
      #endif
    }
    clipsToBounds = place != .whole
    var context = parent
    context.presentationAnchor = self
    context.isActiveTabPane = active
    if !active {
      context.titlebarTrailingItems = nil
    } else if !wasActive {
      context.titlebarTrailingItems?(nil)
    }
    context.isTabContentHidden = hidden
    context.hostsConversationToolbar = !parent.hostsSessionChrome
    if hidden {
      context.layoutWidth = width
    } else {
      lastVisibleWidth = parent.layoutWidth
    }
    return context
  }

  func mount(_ view: NativeView) {
    content = view
    addSubview(view)
  }

  override func arrange(in rect: CGRect) {
    guard let content else { return }
    let minimum = UnmeasuredMinimum.column
    if !isHidden, rect.width > minimum.width, rect.height > minimum.height {
      lastVisibleSize = rect.size
    }
    let size = isHidden ? lastVisibleSize ?? rect.size : rect.size
    let target = CGRect(origin: rect.origin, size: size)
    guard target != content.frame else { return }
    LayoutTally.count(isHidden ? "hidden tab place" : "shown tab place")
    content.place(in: target)
  }
}

final class KeptTabsSurface<Item: Identifiable>: NativeLayoutView {
  private var slots: [Item.ID: KeptTabSlot] = [:]
  private var tabs: KeptAliveTabs<Item>?
  private var context = NativeViewContext()
  private var lastColumnSize: CGSize?
  private var needsRefresh = false

  func show(_ next: KeptAliveTabs<Item>, in context: NativeViewContext, refresh: Bool = true) {
    self.tabs = next
    self.context = context
    if refresh { needsRefresh = true }
    arrange(in: bounds)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    LayoutTally.count("kept tabs measure")
    if limit.width == nil || limit.height == nil, let tabs,
      let shown = tabs.items.first(where: { tabs.place($0) == .whole }),
      let content = slots[shown.id]?.content
    {
      return content.contentSizeThatFits(width: limit.width, height: limit.height)
    }
    return super.preferredSize(in: limit)
  }

  override func arrange(in rect: CGRect) {
    guard let tabs, !rect.isEmpty else { return }
    #if os(macOS)
      guard rect.height > UnmeasuredMinimum.column.height || lastColumnSize != nil else { return }
    #endif
    if rect.height > UnmeasuredMinimum.column.height || lastColumnSize == nil {
      lastColumnSize = rect.size
    }
    LayoutTally.count("kept tabs place")
    if needsRefresh {
      needsRefresh = false
      reconcile(tabs)
    }
    position(tabs, in: rect)
  }

  private func position(_ tabs: KeptAliveTabs<Item>, in rect: CGRect) {
    let panes = TabSplitLayout(width: rect.width, fraction: tabs.fraction, hinge: tabs.hinge)
    let tiles = tabs.layout?.geometry(in: rect).panes
    for item in tabs.items {
      guard let slot = slots[item.id] else { continue }
      switch tabs.place(item) {
      case .whole: slot.place(in: rect)
      case .hidden: slot.place(in: CGRect(origin: rect.origin, size: lastColumnSize ?? rect.size))
      case .pane(let pane, _): slot.place(in: panes.frame(of: pane, in: rect))
      case .tile(let key, _):
        if let tile = tiles?.first(where: { $0.key == key }) { slot.place(in: tile.frame) }
      }
      slot.arrange(in: slot.bounds)
    }
  }

  private func reconcile(_ tabs: KeptAliveTabs<Item>) {
    let kept = Set(tabs.items.map(\.id))
    for (key, slot) in slots where !kept.contains(key) {
      slot.removeFromSuperview()
      slots.removeValue(forKey: key)
    }
    // Quiet the old pane before the new tab publishes its commands.
    let ordered = tabs.items.sorted { tabs.place($0) == .hidden && tabs.place($1) != .hidden }
    for item in ordered {
      let slot = slots[item.id] ?? KeptTabSlot()
      if slots[item.id] == nil {
        slots[item.id] = slot
        addSubview(slot)
      }
      guard let environment = slot.prepare(tabs.place(item), in: context) else { continue }
      if let view = slot.content {
        tabs.updateContent(view, item, environment)
      } else {
        slot.mount(tabs.content(item, environment))
      }
    }
  }
}
