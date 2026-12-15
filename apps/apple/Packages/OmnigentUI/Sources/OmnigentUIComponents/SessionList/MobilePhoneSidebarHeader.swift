#if os(iOS)
  import OmnigentAuthUI
  import OmnigentPlatform
  import UIKit

  struct MobilePhoneSidebarHeader: NativeControlConfiguration {
    let sidebar: SidebarView
    let page: PhoneSidebarSection
    let back: () -> Void

    typealias Coordinator = Void
    typealias Control = MobilePhoneSidebarHeaderView
    func makeControl(context: Context) -> MobilePhoneSidebarHeaderView { .init() }

    func refresh(_ view: MobilePhoneSidebarHeaderView, context: Context) {
      view.show(self, environment: context.environment)
    }

    func measure(
      _ proposal: ControlSizeLimit, control uiView: MobilePhoneSidebarHeaderView, context: Context
    ) -> CGSize? {
      uiView.size(width: proposal.width)
    }
  }

  /// The brand and server switcher stay mounted when navigating into the phone's directory pages.
  final class MobilePhoneSidebarHeaderView: UIView {
    private let home = MobileSidebarHeaderView()
    private let back = TouchPrimaryActionButton(type: .system)
    private let title = UILabel()
    private let actions = MobileSidebarHeadingActions(frame: .zero)
    private let close = TouchPrimaryActionButton(type: .system)
    private var goBack: (() -> Void)?
    private var dismiss: (() -> Void)?
    private let closeSize: CGFloat = 48
    private let homeInset: CGFloat = 28

    override init(frame: CGRect) {
      super.init(frame: frame)
      title.lineBreakMode = .byTruncatingTail
      title.textColor = PhoneSidebarStyle.ink
      title.accessibilityTraits.insert(.header)
      back.setImage(UIImage(systemName: "chevron.backward"), for: .normal)
      back.accessibilityIdentifier = "phone-sidebar-back"
      back.addAction(UIAction { [weak self] _ in self?.goBack?() }, for: .primaryActionTriggered)
      close.setImage(UIImage(systemName: "sidebar.left"), for: .normal)
      close.accessibilityIdentifier = "phone-sidebar-close"
      close.addAction(UIAction { [weak self] _ in self?.dismiss?() }, for: .primaryActionTriggered)
      close.layer.cornerRadius = closeSize / 2
      close.backgroundColor = .systemBackground
      close.layer.borderWidth = 1
      for button in [back, close] {
        button.tintColor = PhoneSidebarStyle.ink
        button.isPointerInteractionEnabled = true
      }
      actions.tintColor = PhoneSidebarStyle.ink
      for view in [home, back, title, actions, close] as [UIView] { addSubview(view) }
    }

    required init?(coder: NSCoder) { nil }

    func show(_ next: MobilePhoneSidebarHeader, environment: NativeViewContext) {
      let sidebar = next.sidebar
      let isHome = next.page == .home
      let rtl = environment.layoutDirection == .rightToLeft
      semanticContentAttribute = rtl ? .forceRightToLeft : .forceLeftToRight
      goBack = isHome ? nil : next.back
      dismiss = sidebar.closePhoneSidebar
      home.isHidden = !isHome
      back.isHidden = isHome
      title.isHidden = isHome
      close.isHidden = dismiss == nil
      back.isEnabled = environment.isEnabled
      close.isEnabled = environment.isEnabled
      back.accessibilityLabel = String(localized: "Back", locale: environment.locale)
      close.accessibilityLabel = String(localized: "Close sidebar", locale: environment.locale)
      close.layer.borderColor =
        PhoneSidebarStyle.divider.resolved(in: environment).cgColor
      if isHome {
        let source = MobileSidebarHeader(
          state: sidebar.state, actions: sidebar.actions,
          brand: environment.appBranding?.name ?? AppBranding.defaultAppName,
          openSearch: environment.openCommandPalette.map { action in { action() } })
        home.show(source, environment: environment)
      } else {
        let traits = UITraitCollection(
          preferredContentSizeCategory: environment.dynamicTypeSize.category)
        title.font = .preferredFont(forTextStyle: .headline, compatibleWith: traits)
        title.textAlignment = rtl ? .right : .left
        title.text =
          next.page == .projects
          ? String(localized: "Projects", locale: environment.locale)
          : String(localized: "All sessions", locale: environment.locale)
      }
      if next.page == .projects {
        actions.show(
          sidebar.projectHeadingControls, title: "Projects",
          account: sidebar.state.disclosureAccount, environment: environment)
      } else {
        actions.clear()
      }
      invalidateIntrinsicContentSize()
      setNeedsLayout()
    }

    override var intrinsicContentSize: CGSize { size(width: nil) }

    func size(width: CGFloat?) -> CGSize {
      let proposed = width.flatMap { $0.isFinite ? max(0, $0) : nil }
      let button = close.isHidden ? 0 : closeSize
      let content: CGSize
      if home.isHidden {
        content = CGSize(
          width: Theme.Control.target + title.intrinsicContentSize.width + actions.idealWidth,
          height: max(Theme.Control.target, title.intrinsicContentSize.height))
      } else {
        let padding = homeInset + Theme.Spacing.small
        let brand = home.frames(width: proposed.map { max(0, $0 - button - padding) }).size
        content = CGSize(
          width: brand.width + padding, height: brand.height + 2 * Theme.Spacing.small)
      }
      return CGSize(
        width: proposed ?? (content.width + button), height: max(content.height, button))
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
      func place(_ view: UIView, start: CGFloat, width: CGFloat, height: CGFloat) {
        view.frame = CGRect(
          x: rtl ? bounds.width - start - width : start, y: (bounds.height - height) / 2,
          width: width, height: height)
      }
      let end = bounds.width - (close.isHidden ? 0 : closeSize)
      if !close.isHidden { place(close, start: end, width: closeSize, height: closeSize) }
      if home.isHidden {
        let target = Theme.Control.target
        let width = actions.fit(in: end - target - title.intrinsicContentSize.width)
        place(back, start: 0, width: target, height: target)
        place(title, start: target, width: max(0, end - width - target), height: bounds.height)
        if !actions.isHidden { place(actions, start: end - width, width: width, height: target) }
      } else {
        let width = max(0, end - homeInset - Theme.Spacing.small)
        place(home, start: homeInset, width: width, height: home.frames(width: width).size.height)
      }
    }
  }
#endif
