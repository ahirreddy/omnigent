#if os(iOS)
  import SwiftUI
  import UIKit

  /// Hidden activity on a project header or its full-width paging button.
  struct MobileProjectActivity: UIViewRepresentable {
    let projectID: String
    let hidden: SidebarHiddenMarker?
    var more: SidebarProjectMore?

    func makeUIView(context: Context) -> MobileProjectActivityButton { .init() }

    func updateUIView(_ view: MobileProjectActivityButton, context: Context) {
      view.show(self, environment: context.environment)
    }

    static func dismantleUIView(_ view: MobileProjectActivityButton, coordinator: ()) {
      view.clear()
    }
  }

  final class MobileProjectActivityButton: UIButton {
    private let name = UILabel()
    private let indicator = MobileSessionIndicatorView()
    private let observation = SidebarHiddenActivity()
    private let tooltip = UIToolTipInteraction()
    private var source: MobileProjectActivity?
    private var marker: SidebarMarker?
    private var environment = EnvironmentValues()

    override init(frame: CGRect) {
      super.init(frame: frame)
      name.textColor = .secondaryLabel
      name.lineBreakMode = .byTruncatingTail
      for view in [name, indicator] as [UIView] {
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.accessibilityElementsHidden = true
        addSubview(view)
      }
      accessibilityElements = []
      addInteraction(tooltip)
      addTarget(self, action: #selector(loadMore), for: .primaryActionTriggered)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ next: MobileProjectActivity, environment: EnvironmentValues) {
      if next.projectID != source?.projectID {
        observation.cancel()
        marker = nil
      }
      source = next
      self.environment = environment
      semanticContentAttribute =
        environment.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      isUserInteractionEnabled = next.more != nil
      isEnabled = environment.isEnabled && next.more?.isWaiting != true
      name.text = next.more?.title
      name.isHidden = next.more == nil
      accessibilityIdentifier = next.more.map { "project-show-more-\($0.projectID)" }
      render(marker)
      if window != nil { observe() }
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window == nil { observation.cancel() } else { observe() }
    }

    func clear() {
      observation.cancel()
      source = nil
    }

    private func observe() {
      observation.show(source?.hidden) { [weak self] marker in self?.render(marker) }
    }

    @objc private func loadMore() { source?.more?.more() }

    override func accessibilityActivate() -> Bool {
      guard isEnabled, let more = source?.more else { return false }
      more.more()
      return true
    }

    private func render(_ next: SidebarMarker?) {
      marker = next
      let traits = UITraitCollection {
        $0.preferredContentSizeCategory = UIContentSizeCategory(environment.dynamicTypeSize)
        $0.legibilityWeight = environment.legibilityWeight == .bold ? .bold : .regular
      }
      name.font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits)
      name.alpha = isEnabled ? 1 : 0.5
      indicator.show(
        next.map { MobileSessionIndicator(marker: $0, in: environment) } ?? .none,
        caption: .preferredFont(forTextStyle: .caption1, compatibleWith: traits),
        small: .preferredFont(forTextStyle: .caption2, compatibleWith: traits),
        bold: environment.legibilityWeight == .bold)
      accessibilityTraits = source?.more == nil ? .staticText : .button
      if !isEnabled { accessibilityTraits.insert(.notEnabled) }
      isAccessibilityElement = source?.more != nil || next != nil
      accessibilityLabel = [source?.more?.title, next?.accessibilityText].compactMap(\.self)
        .joined(separator: ", ")
      if case .needsYou(let count) = next {
        tooltip.defaultToolTip = NeedsYouCapsule.help(requests: count)
      } else {
        tooltip.defaultToolTip = nil
      }
      invalidateIntrinsicContentSize()
      setNeedsLayout()
    }

    private var badgeSize: CGSize {
      indicator.isHidden
        ? .zero : indicator.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
    }

    override var intrinsicContentSize: CGSize {
      let badge = badgeSize
      guard !name.isHidden else { return badge }
      return CGSize(
        width: SessionFamilyMetrics.folderNoteIndent + name.intrinsicContentSize.width + 4
          + badge.width,
        height: max(badge.height, name.intrinsicContentSize.height))
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
      let badge = badgeSize
      indicator.frame = CGRect(
        x: rtl ? 0 : bounds.width - badge.width, y: (bounds.height - badge.height) / 2,
        width: badge.width, height: badge.height)
      let inset = SessionFamilyMetrics.folderNoteIndent
      name.frame = CGRect(
        x: rtl ? badge.width + 4 : inset, y: 0,
        width: max(0, bounds.width - inset - 4 - badge.width), height: bounds.height)
    }
  }
#endif
