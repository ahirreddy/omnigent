import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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
