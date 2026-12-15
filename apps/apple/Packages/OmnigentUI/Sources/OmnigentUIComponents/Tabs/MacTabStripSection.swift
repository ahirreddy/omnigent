#if os(macOS)
  import AppKit
  import OmnigentPlatform

  /// The fixed pinned tabs and the scrolling tabs in one pane of the window strip.
  struct MacTabStripSection: NativeControlConfiguration {
    let section: TabStripSection
    let origin: CGPoint

    typealias Coordinator = Void
    typealias Control = MacTabStripSectionView
    func makeControl(context: Context) -> MacTabStripSectionView {
      MacTabStripSectionView()
    }

    func measure(
      _ proposal: ControlSizeLimit, control nsView: MacTabStripSectionView, context: Context
    ) -> CGSize? {
      CGSize(
        width: proposal.width ?? nsView.bounds.width, height: proposal.height ?? TabMetrics.height)
    }

    func refresh(_ view: MacTabStripSectionView, context: Context) {
      view.update(section, origin: origin, environment: context.environment)
    }
  }

  final class MacTabStripSectionView: NSView {
    private let scrolling = MacTabScrollViewport(pinned: false)
    private var pinned: MacTabScrollViewport?
    private let divider = NSBox()
    private var placement: TabStripSectionLayout?

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      addSubview(scrolling)
      divider.boxType = .separator
      divider.isHidden = true
      divider.setAccessibilityElement(false)
      addSubview(divider)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(_ section: TabStripSection, origin: CGPoint, environment: NativeViewContext) {
      func group(_ tabs: [TabItemState], pinned: Bool) -> MacTabStripGroup {
        MacTabStripGroup(
          tabs: tabs, activeID: section.activeID, isFocused: section.isFocused,
          isSplit: section.isSplit, isInTitlebar: section.isInTitlebar,
          numberedPanes: section.numberedPanes, actions: section.actions, drag: section.drag,
          origin: origin, dragChanged: section.dragChanged, dragEnded: section.dragEnded,
          pinned: pinned)
      }

      let pinnedTabs = section.tabs.filter(\.isPinned)
      let next = TabStripSectionLayout(
        pinnedCount: pinnedTabs.count, rightToLeft: environment.layoutDirection == .rightToLeft,
        dividerWidth: 1)
      if placement != next {
        placement = next
        needsLayout = true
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
      if divider.isHidden != pinnedTabs.isEmpty { divider.isHidden = pinnedTabs.isEmpty }
      scrolling.update(
        group(
          pinnedTabs.isEmpty ? section.tabs : section.tabs.filter { !$0.isPinned }, pinned: false),
        environment: environment)
    }

    override func layout() {
      super.layout()
      guard let frames = placement?.frames(in: bounds) else { return }
      if let pinned {
        if pinned.frame != frames.pinned { pinned.frame = frames.pinned }
        if divider.frame != frames.divider { divider.frame = frames.divider }
      }
      if scrolling.frame != frames.scrolling { scrolling.frame = frames.scrolling }
    }
  }
#endif
