public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// A window's tabs: one shown, or two side by side in panes with a draggable divider, and the
/// rest kept built out of sight (``KeptAliveTabs``). Both panes look the same; the strip marks
/// the focused pane's tab. The focused pane publishes its menu commands
/// (``NativeViewContext/isActiveTabPane``); a click or tap in the other pane focuses it.
///
/// A tab is the same view shown whole, in a pane or hidden, so splitting, unsplitting and
/// showing another session's tabs build nothing that was built.
///
/// At compact widths, and where both panes would be narrower than
/// ``TabSplitState/minimumPaneWidth``, only the focused pane shows; the split comes back when
/// the window widens. On an unfolded iPhone Duo the panes sit either side of the hinge.
///
/// While a tab is dragged out of the strip (``TabDragTracker``), the content previews where it
/// would land: the other pane of a split, or either edge of a single pane.
public struct TabSplitView<Item: Identifiable> {
  fileprivate let items: [Item]
  fileprivate let shownID: Item.ID
  fileprivate let paneOf: (Item) -> TabPane?
  fileprivate let split: TabSplitState?
  fileprivate let layout: PaneLayout<String>?
  fileprivate let actions: TabActions
  private let updateContent: (NativeView, Item, NativeViewContext) -> Void
  private let content: (Item, NativeViewContext) -> NativeView

  /// Shows the selected tabs in the saved pane layout.
  public init(
    _ tabs: [Item], shownID: String, split: TabSplitState?, layout: PaneLayout<String>? = nil,
    actions: TabActions,
    updateContent: @escaping (NativeView, Item, NativeViewContext) -> Void = { _, _, _ in },
    content: @escaping (Item, NativeViewContext) -> NativeView
  ) where Item.ID == String {
    items = tabs
    self.shownID = shownID
    self.layout = layout
    paneOf = { tab in TabPane.allCases.first { split?.activeID($0) == tab.id } }
    self.split = split
    self.actions = actions
    self.updateContent = updateContent
    self.content = content
  }

  /// Provides one native view for each side of a two-pane split.
  public init(
    split: TabSplitState?, actions: TabActions,
    updateContent: @escaping (NativeView, TabPane, NativeViewContext) -> Void = { _, _, _ in },
    content: @escaping (TabPane, NativeViewContext) -> NativeView
  ) where Item == TabPane {
    layout = nil
    items = split == nil ? [.leading] : TabPane.allCases
    shownID = split?.focused ?? .leading
    paneOf = { $0 }
    self.split = split
    self.actions = actions
    self.updateContent = updateContent
    self.content = content
  }

  /// Builds a tab region with its divider and drop targets.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = TabSplitSurface<Item>()
    view.show(self, in: context)
    return view
  }

  /// Reconciles panes and actions on the existing tab region.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? TabSplitSurface<Item>)?.show(self, in: context)
  }

  fileprivate func keptTabs(in region: TabSplitRegion) -> KeptAliveTabs<Item> {
    let tileIDs = region.tree.map { Set($0.keys) } ?? []
    return KeptAliveTabs(
      items, fraction: region.fraction, hinge: region.hinge, layout: region.tree,
      place: { item in
        if !tileIDs.isEmpty, let key = item.id as? String {
          return tileIDs.contains(key) ? .tile(key, isFocused: item.id == shownID) : .hidden
        }
        if let split = region.classic {
          return paneOf(item).map { .pane($0, isFocused: $0 == split.focused) } ?? .hidden
        }
        return item.id == shownID ? .whole : .hidden
      }, updateContent: updateContent, content: content)
  }

  fileprivate func dropLayout(in region: TabSplitRegion) -> PaneLayout<String>? {
    if let tree = region.tree { return tree }
    guard actions.showTabInPane != nil, !region.compact else { return nil }
    if let split = region.classic, let left = split.leadingID, let right = split.trailingID {
      return .split(
        axis: .columns, ratio: region.fraction, first: .pane(left), second: .pane(right))
    }
    return (shownID as? String).map { .pane($0) }
  }
}

nonisolated extension TabPane: Identifiable {
  /// The pane itself: a split has one of each.
  public var id: Self { self }
}

private struct TabSplitRegion: Equatable {
  var classic: TabSplitState?
  var tree: PaneLayout<String>?
  var fraction: Double
  var hinge: CGRect?
  var compact: Bool

  var layout: WorkspaceDividerLayout? {
    if let tree { return .tiled(tree) }
    return classic == nil ? nil : .classic(fraction, hinge: hinge)
  }

  func preview(path: [Int], ratio: Double) -> Self {
    var next = self
    if let tree {
      next.tree = tree.resizing(at: path, to: ratio)
    } else {
      next.fraction = ratio
    }
    return next
  }
}

private final class TabSplitSurface<Item: Identifiable>: NativeLayoutView {
  private let tabs = KeptTabsSurface<Item>()
  private var model: TabSplitView<Item>?
  private var context = NativeViewContext()
  private var source: TabSplitRegion?
  private var preview: TabSplitRegion?
  private var refresh = false
  #if os(macOS)
    private let overlay = MacWorkspacePaneView()
  #else
    private let overlay = MobileWorkspacePaneView()
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(tabs)
    addSubview(overlay)
    attachmentDidChange = { [weak self] attached in
      if !attached { self?.preview = nil }
      self?.requestLayout()
    }
    #if os(iOS)
      overlay.observeInteractions(on: self)
      registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (view: Self, _) in
        view.requestLayout()
      }
    #endif
  }

  func show(_ next: TabSplitView<Item>, in context: NativeViewContext) {
    self.context = context
    model = next
    refresh = true
    arrange(in: bounds)
  }

  override func arrange(in rect: CGRect) {
    guard let model, !rect.isEmpty else { return }
    let saved = region(for: model, width: rect.width)
    let placementChanged = source?.classic != saved.classic || source?.tree != saved.tree
    if source != saved { preview = nil }
    source = saved
    let current = preview ?? saved
    let update = refresh || placementChanged
    refresh = false
    tabs.place(in: rect)
    tabs.show(model.keptTabs(in: current), in: context, refresh: update)
    overlay.place(in: rect)
    let tracker = context.isTabContentHidden ? nil : context.tabDragTracker
    let drop = model.dropLayout(in: current)
    if let tracker { track(current, drop: drop, in: tracker) }
    let dividers = controls(for: current, source: saved)
    #if os(macOS)
      let host = MacWorkspacePaneHost(
        controls: dividers, classic: current.classic, fraction: current.fraction,
        isTiled: current.tree != nil, tracker: tracker,
        focus: { [weak self] in self?.focusPane(at: $0) })
      host.refresh(overlay, context: .init(coordinator: (), environment: context))
    #else
      overlay.show(
        .init(dividers: dividers, classic: current.classic, drop: drop, actions: model.actions),
        in: context,
        focus: { [weak self] in self?.focusPane(at: $0) },
        cancel: { [weak self] in self?.setPreview(nil) })
    #endif
  }

  private func region(for model: TabSplitView<Item>, width: CGFloat) -> TabSplitRegion {
    #if os(macOS)
      let compact = false
      let tree = model.layout
      let hinge: CGRect? = nil
    #else
      let compact = traitCollection.horizontalSizeClass == .compact
      let hinge = sideBySideHinge()
      let tree = compact ? nil : model.layout
    #endif
    let classic = !compact && tree == nil && TabSplitState.fits(width: width) ? model.split : nil
    return TabSplitRegion(
      classic: classic, tree: tree, fraction: classic?.fraction ?? 0.5, hinge: hinge,
      compact: compact)
  }

  private func track(
    _ region: TabSplitRegion, drop: PaneLayout<String>?, in tracker: TabDragTracker
  ) {
    let frame = tabCoordinates
    tracker.contentFrame = frame
    tracker.tileLayout = drop
    tracker.isSplit = region.classic != nil
    var position: CGFloat?
    if region.classic != nil {
      let panes = TabSplitLayout(width: frame.width, fraction: region.fraction, hinge: region.hinge)
      position = frame.minX + panes.leading + panes.gap / 2
    }
    if tracker.dividerX != position { tracker.dividerX = position }
  }

  private func focusPane(at point: CGPoint) {
    guard let model, let region = preview ?? source, !context.isTabContentHidden else { return }
    if let tree = region.tree {
      if let pane = tree.pane(at: point, in: bounds), pane.key != model.shownID as? String {
        model.actions.select(pane.key)
      }
      return
    }
    let layout = TabSplitLayout(width: bounds.width, fraction: region.fraction, hinge: region.hinge)
    guard let pane = layout.pane(at: point.x), let classic = region.classic, pane != classic.focused
    else { return }
    model.actions.focusPane?(pane)
  }

  private func setPreview(_ value: TabSplitRegion?) {
    guard value != preview else { return }
    preview = value
    requestLayout()
  }

  private func controls(for current: TabSplitRegion, source: TabSplitRegion)
    -> WorkspacePaneDividers?
  {
    guard let layout = current.layout, let saved = source.layout else { return nil }
    return WorkspacePaneDividers(
      layout: layout, source: saved,
      drag: { [weak self] path, ratio in self?.setPreview(source.preview(path: path, ratio: ratio))
      },
      commit: { [weak self] path, ratio in
        self?.setPreview(nil)
        if source.tree != nil {
          self?.model?.actions.resizePane?(path, ratio)
        } else {
          self?.model?.actions.setSplitFraction?(ratio)
        }
      })
  }
}

extension NativeView {
  /// Window coordinates with a top-left origin for strip and pane drag targets.
  var tabCoordinates: CGRect {
    var frame = convert(bounds, to: nil)
    #if os(macOS)
      frame.origin.y = (unsafe window?.contentLayoutRect.maxY ?? 0) - frame.maxY
    #endif
    return frame
  }
}
