#if os(iOS)
  import OmnigentPlatform
  import UIKit

  struct MobileTabStripSection: NativeControlConfiguration {
    let section: TabStripSection

    typealias Coordinator = Void
    typealias Control = MobileTabStripSectionView
    func makeControl(context: Context) -> MobileTabStripSectionView { MobileTabStripSectionView() }

    func measure(
      _ proposal: ControlSizeLimit, control uiView: MobileTabStripSectionView, context: Context
    ) -> CGSize? {
      CGSize(width: proposal.width ?? uiView.bounds.width, height: TabMetrics.height)
    }

    func refresh(_ view: MobileTabStripSectionView, context: Context) {
      view.update(section, environment: context.environment)
    }
  }

  final class MobileTabStripSectionView: UIView {
    private let scope = UUID()
    private let scrolling = MobileTabStripList()
    private var pinned: MobileTabStripList?
    private let divider = UIView()
    private var placement: TabStripSectionLayout?

    override init(frame: CGRect) {
      super.init(frame: frame)
      divider.backgroundColor = .separator
      divider.isUserInteractionEnabled = false
      divider.isHidden = true
      addSubview(divider)
      addSubview(scrolling)
    }

    required init?(coder: NSCoder) { nil }

    func update(_ section: TabStripSection, environment: NativeViewContext) {
      let pins = section.tabs.filter(\.isPinned)
      let next = TabStripSectionLayout(
        pinnedCount: pins.count, rightToLeft: environment.layoutDirection == .rightToLeft,
        dividerWidth: 1 / max(1, environment.displayScale))
      if placement != next {
        placement = next
        semanticContentAttribute = next.rightToLeft ? .forceRightToLeft : .forceLeftToRight
        divider.isHidden = pins.isEmpty
        setNeedsLayout()
      }
      if pins.isEmpty {
        pinned?.removeFromSuperview()
        pinned = nil
      } else {
        let list = pinned ?? MobileTabStripList()
        if pinned == nil {
          insertSubview(list, belowSubview: divider)
          pinned = list
        }
        list.update(
          .init(section: section, tabs: pins, scope: scope, pinned: true), environment: environment)
      }
      scrolling.update(
        .init(
          section: section,
          tabs: pins.isEmpty ? section.tabs : section.tabs.filter { !$0.isPinned },
          scope: scope, pinned: false),
        environment: environment)
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      guard let frames = placement?.frames(in: bounds) else { return }
      if let pinned {
        if pinned.frame != frames.pinned { pinned.frame = frames.pinned }
        if divider.frame != frames.divider { divider.frame = frames.divider }
      }
      if scrolling.frame != frames.scrolling { scrolling.frame = frames.scrolling }
    }
  }
#endif
