#if os(iOS)
  import OmnigentPlatform
  import UIKit

  /// The phone uses its own session and tab controls. A tablet keeps history and page tools here.
  final class BrowserTouchTopBar: NativeLayoutView {
    let omnibox: BrowserOmniboxField
    private let session = BrowserButton(
      "Sessions", icon: "chevron.backward", identifier: "browser.sessions", style: .plain)
    private let overview: UIView?
    private let history: [BrowserNavigationButton]
    private let design: BrowserDesignToolButtons
    private let share: BrowserShareButton
    private let profiles: BrowserProfileMenu
    private let menu: BrowserPageMenu
    private let model: BrowserTabModel
    private var editing = false

    init(
      model: BrowserTabModel, environment: BrowserEnvironment,
      showSessions: (@MainActor () -> Void)? = nil, tabsButton: UIView? = nil,
      sheet: @escaping (BrowserTabSheet) -> Void
    ) {
      self.model = model
      history = [.back, .forward].map { BrowserNavigationButton(model: model, action: $0) }
      omnibox = BrowserOmniboxField(model: model, environment: environment)
      overview = tabsButton
      design = BrowserDesignToolButtons(tools: model.designTools)
      share = BrowserShareButton(model: model)
      profiles = BrowserProfileMenu(model: model, environment: environment, sheet: sheet)
      menu = BrowserPageMenu(model: model, environment: environment, sheet: sheet)
      super.init(frame: .zero)
      identify("browser.addressBar")
      session.pressed = showSessions
      session.configuration?.baseForegroundColor = .label
      for button in history { addSubview(button) }
      for child in [omnibox, design, share, profiles, menu, session] as [UIView] {
        addSubview(child)
      }
      if let overview { addSubview(overview) }
      for item in [session, overview].compactMap({ $0 }) {
        item.backgroundColor = .tertiarySystemFill
        item.cornerConfiguration = .capsule()
      }
      omnibox.editingChanged = { [weak self] active in
        guard let self else { return }
        editing = active
        requestLayout()
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.25) {
          self.layoutIfNeeded()
        }
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func arrange(in rect: CGRect) {
      let compact = traitCollection.horizontalSizeClass == .compact
      let appControls = compact && session.pressed != nil && overview != nil && !editing
      let tablet = !compact && !editing
      session.isHidden = !appControls
      overview?.isHidden = !appControls
      for item in history { item.isHidden = !tablet }
      for item in [share, profiles, menu] as [UIView] { item.isHidden = !tablet }
      design.isHidden = !tablet || !model.offersDesignTools
      var offset: CGFloat = compact ? 12 : 16
      let inset = offset
      let gap: CGFloat = compact ? 8 : 4
      let rtl = isLayoutRightToLeft
      func item(_ control: UIView, width: CGFloat = 44) {
        control.place(
          in: CGRect(x: rtl ? rect.width - offset - width : offset, y: 6, width: width, height: 44))
        offset += width + gap
      }
      if appControls { item(session) }
      if tablet { for button in history { item(button) } }
      let profileWidth = min(100, profiles.intrinsicContentSize.width)
      var remaining = appControls ? 44 + gap : 0
      if tablet {
        remaining += 88 + profileWidth + 3 * gap
        if !design.isHidden { remaining += 88 + gap }
      }
      item(omnibox, width: max(0, rect.width - offset - inset - remaining))
      if appControls, let overview { item(overview) }
      if tablet {
        if !design.isHidden { item(design, width: 88) }
        item(share)
        item(profiles, width: profileWidth)
        item(menu)
      }
      omnibox.positionSuggestions()
    }
  }
#endif
