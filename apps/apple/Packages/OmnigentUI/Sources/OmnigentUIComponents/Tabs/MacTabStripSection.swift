#if os(macOS)
  import AppKit
  import SwiftUI

  /// The fixed pinned tabs and the scrolling tabs in one pane of the window strip.
  struct MacTabStripSection: NSViewRepresentable {
    let section: TabStripSection
    let origin: CGPoint

    func makeNSView(context: Context) -> MacTabStripSectionView {
      MacTabStripSectionView()
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize, nsView: MacTabStripSectionView, context: Context
    ) -> CGSize? {
      CGSize(
        width: proposal.width ?? nsView.bounds.width, height: proposal.height ?? TabMetrics.height)
    }

    func updateNSView(_ view: MacTabStripSectionView, context: Context) {
      view.update(section, origin: origin, environment: context.environment)
    }
  }

  final class MacTabStripSectionView: NSView {
    private let scrolling = MacTabScrollViewport(pinned: false)
    private var pinned: MacTabScrollViewport?
    private let divider = NSBox()
    private var pinnedWidth: CGFloat = 0
    private var rightToLeft = false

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

    func update(_ section: TabStripSection, origin: CGPoint, environment: EnvironmentValues) {
      func group(_ tabs: [TabItemState], pinned: Bool) -> MacTabStripGroup {
        MacTabStripGroup(
          tabs: tabs, activeID: section.activeID, isFocused: section.isFocused,
          isSplit: section.isSplit, isInTitlebar: section.isInTitlebar,
          numberedPanes: section.numberedPanes, actions: section.actions, drag: section.drag,
          origin: origin, dragChanged: section.dragChanged, dragEnded: section.dragEnded,
          pinned: pinned)
      }

      let pinnedTabs = section.tabs.filter(\.isPinned)
      rightToLeft = environment.layoutDirection == .rightToLeft
      pinnedWidth = TabMetrics.pinnedGroupWidth(count: pinnedTabs.count)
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
      divider.isHidden = pinnedTabs.isEmpty
      scrolling.update(
        group(section.tabs.filter { !$0.isPinned }, pinned: false), environment: environment)
      needsLayout = true
    }

    override func layout() {
      super.layout()
      let gap = Theme.Spacing.extraSmall
      let leading = pinned == nil ? 0 : pinnedWidth + 2 * gap + 1
      func frame(_ start: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
        CGRect(
          x: rightToLeft ? bounds.maxX - start - width : bounds.minX + start,
          y: bounds.midY - height / 2, width: width, height: height)
      }
      if let pinned {
        let pins = frame(0, pinnedWidth, TabMetrics.height)
        if pinned.frame != pins { pinned.frame = pins }
        let separator = frame(pinnedWidth + gap, 1, TabMetrics.height - 12)
        if divider.frame != separator { divider.frame = separator }
      }
      let tabs = frame(leading, max(0, bounds.width - leading - gap), bounds.height)
      if scrolling.frame != tabs { scrolling.frame = tabs }
    }
  }
#endif
