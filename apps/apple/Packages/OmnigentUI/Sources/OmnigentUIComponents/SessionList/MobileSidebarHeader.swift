#if os(iOS)
  import OmnigentPlatform
  import UIKit

  struct MobileSidebarHeader: NativeControlConfiguration {
    let state: SidebarViewState
    let actions: SidebarActions
    let brand: String
    let openSearch: (() -> Void)?

    typealias Coordinator = Void
    typealias Control = MobileSidebarHeaderView
    func makeControl(context: Context) -> MobileSidebarHeaderView { MobileSidebarHeaderView() }

    func refresh(_ view: MobileSidebarHeaderView, context: Context) {
      view.show(self, environment: context.environment)
    }

    func measure(
      _ proposal: ControlSizeLimit, control uiView: MobileSidebarHeaderView, context: Context
    ) -> CGSize? {
      uiView.frames(width: proposal.width).size
    }
  }

  final class MobileSidebarHeaderView: UIView {
    private let brand = UIButton(type: .custom)
    private let server = MobileSidebarServerMenu.makeButton()
    private let search = TouchPrimaryActionButton(type: .system)
    private var newSession: (() -> Void)?
    private var openSearch: (() -> Void)?
    private var brandSize = CGSize.zero
    private var serverSize: CGSize?
    private var presentation: Presentation?
    private var textTraits = UITraitCollection()

    private struct Presentation: Equatable {
      let name: String
      let interactive: Bool
      let showsSearch: Bool
      let enabled: Bool
      let rightToLeft: Bool
      let locale: Locale
      let size: InterfaceTextSize
      let bold: Bool
    }

    override init(frame: CGRect) {
      super.init(frame: frame)
      brand.setTitleColor(.label, for: .normal)
      brand.titleLabel?.lineBreakMode = .byTruncatingTail
      brand.addAction(
        UIAction { [weak self] _ in self?.newSession?() }, for: .primaryActionTriggered)
      search.accessibilityIdentifier = "sidebar-search"
      search.setImage(UIImage(systemName: "magnifyingglass"), for: .normal)
      search.tintColor = .secondaryLabel
      search.addAction(
        UIAction { [weak self] _ in self?.openSearch?() }, for: .primaryActionTriggered)
      for button in [brand, server, search] {
        button.isPointerInteractionEnabled = true
        addSubview(button)
      }
    }

    required init?(coder: NSCoder) { nil }

    func show(_ header: MobileSidebarHeader, environment: NativeViewContext) {
      newSession = header.actions.sessions.newSession
      openSearch = header.openSearch
      let next = Presentation(
        name: header.brand, interactive: newSession != nil, showsSearch: openSearch != nil,
        enabled: environment.isEnabled, rightToLeft: environment.layoutDirection == .rightToLeft,
        locale: environment.locale, size: environment.dynamicTypeSize,
        bold: environment.legibilityWeight == .bold)
      if next.size != presentation?.size || next.bold != presentation?.bold {
        textTraits = UITraitCollection {
          $0.preferredContentSizeCategory = next.size.category
          $0.legibilityWeight = next.bold ? .bold : .regular
        }
      }
      let previousSize = serverSize
      let menu = MobileSidebarServerMenu(state: header.state, actions: header.actions)
      menu.update(server, environment: environment, traits: textTraits)
      server.isHidden = header.state.servers.isEmpty && header.actions.addServer == nil
      serverSize = server.isHidden ? nil : server.intrinsicContentSize
      guard previousSize != serverSize || next != presentation else { return }
      if next != presentation {
        presentation = next
        updateButtons(next)
      }
      invalidateIntrinsicContentSize()
      setNeedsLayout()
    }

    private func updateButtons(_ next: Presentation) {
      semanticContentAttribute = next.rightToLeft ? .forceRightToLeft : .forceLeftToRight
      brand.titleLabel?.font = .preferredFont(forTextStyle: .headline, compatibleWith: textTraits)
      brand.setTitle(next.name, for: .normal)
      brandSize = brand.titleLabel?.intrinsicContentSize ?? .zero
      brand.isEnabled = next.enabled
      brand.isUserInteractionEnabled = next.interactive
      brand.accessibilityTraits = next.interactive ? .button : .header
      brand.accessibilityIdentifier = next.interactive ? "sidebar-brand" : nil
      brand.accessibilityLabel =
        next.interactive
        ? String(localized: "\(next.name), new session", locale: next.locale) : next.name
      brand.toolTip = next.interactive ? String(localized: "New session", locale: next.locale) : nil
      search.isHidden = !next.showsSearch
      search.isEnabled = next.enabled
      search.accessibilityLabel = String(localized: "Search", locale: next.locale)
      search.toolTip = String(localized: "Search (\u{2318}K)", locale: next.locale)
    }

    func frames(width: CGFloat?) -> SidebarHeaderFrames {
      SidebarHeaderFrames(
        width: width, brand: brandSize, server: serverSize,
        tools: search.isHidden ? .zero : CGSize(width: 28, height: 28),
        spacing: Theme.Spacing.small, rightToLeft: presentation?.rightToLeft == true)
    }

    override var intrinsicContentSize: CGSize { frames(width: nil).size }

    override func layoutSubviews() {
      super.layoutSubviews()
      let layout = frames(width: bounds.width)
      brand.frame = layout.brand
      if let frame = layout.server { server.frame = frame }
      search.frame = layout.tools
    }
  }
#endif
