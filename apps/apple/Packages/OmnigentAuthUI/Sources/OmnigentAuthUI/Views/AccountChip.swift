public import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Signed-in account control rendered as a compact chip or sidebar footer row with a menu.
public struct AccountChip: AuthContent {
  /// Visual presentation style for the account control.
  public enum Style: Sendable {
    /// Capsule sized to its content.
    case chip
    /// Full-width row for the foot of the sidebar.
    case sidebarFooter
  }

  private let account: SignedInAccount
  private let style: Style
  private let signOut: (@MainActor () -> Void)?

  /// Creates a chip wired to `actions.signOut`.
  public init(account: SignedInAccount, actions: AuthActions) {
    self.init(account: account, style: .chip, signOut: actions.signOut)
  }

  /// Creates an account control with an explicit style and optional sign-out handler.
  public init(account: SignedInAccount, style: Style, signOut: (@MainActor () -> Void)?) {
    self.account = account
    self.style = style
    self.signOut = signOut
  }

  /// Presents the account menu at its natural width or across the sidebar footer.
  public func render(in view: AuthView) {
    let button = add(to: view)
    if style == .chip { view.preferredWidth = button.chipWidth }
  }

  @discardableResult
  fileprivate func add(to view: AuthView) -> AccountMenu {
    let button = view.row(
      "account", make: { AccountMenu(frame: .zero) }, height: { $0.height(at: $1) })
    button.show(account, chip: style == .chip, signOut: signOut, host: view)
    return button
  }
}

private final class AccountMenu: NativeLayoutView {
  private let surface = NativeCardView(cornerRadius: 8, borderWidth: 0)
  private let avatar = NativeLayoutView(frame: .zero)
  private let initial = NativeLabel("", lines: 1)
  private let name = NativeLabel("", lines: 1)
  private let server = NativeLabel("", secondary: true, lines: 1)
  private let chevron = NativeIcon(symbol: "chevron.up.chevron.down")
  private let menuButton = NativeMenuButton()
  private var hoverTracker: NativeHoverTracker?
  private var hovered = false
  private var chip = false
  private var rtl = false
  private var accent: NativeColor = .controlAccent
  private var account: SignedInAccount?
  private var signOut: (@MainActor () -> Void)?
  private var locale = Locale.current

  private var avatarSize: CGFloat { max(22, ceil(initial.font?.lineHeight ?? 14) + 2) }
  var chipWidth: CGFloat { ceil(max(name.lineWidth, server.lineWidth)) + avatarSize + 54 }
  var rowHeight: CGFloat {
    let textHeight = ceil((name.font?.lineHeight ?? 16) + (server.font?.lineHeight ?? 14))
    return max(AuthMetrics.minControlHeight, max(22, textHeight) + 12)
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    initial.textColor = .white
    initial.align(.center)
    name.lineBreakMode = .byTruncatingTail
    server.lineBreakMode = .byTruncatingMiddle
    avatar.addSubview(initial)
    menuButton.makeTransparentOverlay()
    menuButton.items = { [weak self] in self?.buildMenuItems() ?? [] }
    for decorative in [avatar, initial, name, server, chevron] as [NativeView] {
      decorative.hideFromAccessibility()
    }
    for child in [avatar, name, server, chevron, menuButton] as [NativeView] {
      surface.addSubview(child)
    }
    addSubview(surface)
    hoverTracker = surface.onHover { [weak self] inside in
      guard let self, self.hovered != inside else { return }
      self.hovered = inside
      self.applySurface()
    }
  }

  func show(
    _ value: SignedInAccount, chip: Bool, signOut: (@MainActor () -> Void)?, host: AuthView
  ) {
    let environment = host.context
    self.chip = chip
    self.signOut = signOut
    account = value
    locale = environment.locale
    rtl = environment.rtl
    accent = environment.accent
    menuButton.isEnabled = environment.isEnabled
    chevron.setOpacity(environment.isEnabled ? 1 : 0.5)

    let detailFont = host.authFont(.caption1)
    name.font = host.authFont(.callout, weight: .medium)
    server.font = detailFont
    initial.font = .systemFont(ofSize: detailFont.pointSize, weight: .semibold)
    chevron.show(symbol: "chevron.up.chevron.down", pointSize: detailFont.pointSize)

    initial.value = value.avatarInitial
    name.value = value.userLabel
    server.value = value.server.displayName
    let alignment: NSTextAlignment = rtl ? .right : .left
    name.align(alignment)
    server.align(alignment)
    applyDirection(rtl)

    let label = String(
      localized: "Account: \(value.userLabel) on \(value.server.displayName)", locale: locale)
    let help =
      value.canSignOut && signOut != nil
      ? String(localized: "Shows the account menu with Sign Out", locale: locale) : nil
    menuButton.configureAccessibility(id: "auth.account-chip", label: label, help: help)
    menuButton.setToolTip("\(value.userLabel) on \(value.server.displayName)")
    applySurface()
    invalidateMeasurement()
  }

  func height(at width: CGFloat) -> CGFloat { rowHeight }

  override func arrange(in rect: CGRect) {
    let width = chip ? min(rect.width, chipWidth) : rect.width
    surface.place(x: rtl ? rect.width - width : 0, y: 0, width: width, height: rect.height)
    let bounds = surface.bounds
    let side = avatarSize
    avatar.setSurface(background: accent, cornerRadius: side / 2, continuous: false)
    avatar.place(
      x: rtl ? bounds.width - side - 8 : 8, y: floor((bounds.height - side) / 2),
      width: side, height: side)
    let initialHeight = ceil(initial.font?.lineHeight ?? 14)
    initial.place(
      x: 0, y: floor((side - initialHeight) / 2), width: side, height: initialHeight)
    chevron.place(
      x: rtl ? 8 : bounds.width - 24, y: floor((bounds.height - 16) / 2), width: 16, height: 16)
    let textLeft: CGFloat = rtl ? 32 : side + 16
    let textWidth = max(0, bounds.width - side - 48)
    let nameHeight = ceil(name.font?.lineHeight ?? 16)
    let serverHeight = ceil(server.font?.lineHeight ?? 14)
    let top = floor((bounds.height - (nameHeight + serverHeight)) / 2)
    name.place(x: textLeft, y: top, width: textWidth, height: nameHeight)
    server.place(x: textLeft, y: top + nameHeight, width: textWidth, height: serverHeight)
    menuButton.place(in: bounds)
  }

  private func applySurface() {
    surface.cornerRadius = chip ? rowHeight / 2 : 8
    surface.borderWidth = chip ? 0.5 : 0
    surface.fillColor = chip ? .surfaceFill : (hovered ? .quaternaryFill : .clear)
    surface.borderColor = chip ? .separator : .clear
  }

  private func buildMenuItems() -> [NativeMenuItem] {
    guard let captured = account else { return [] }
    let signOutAction: (@MainActor () -> Void)? = signOut.map { action in
      { @MainActor [weak self] in
        guard let self, self.menuButton.isEnabled, self.account == captured, captured.canSignOut
        else { return }
        action()
      }
    }
    var items = captured.identityMenuItems()
    if let entry = captured.signOutMenuItem(locale: locale, perform: signOutAction) {
      items.append(entry)
    }
    return items
  }
}

private extension SignedInAccount {
  var avatarInitial: String {
    let first = userLabel.first { $0.isLetter || $0.isNumber }
    return first.map { String($0).uppercased() } ?? "?"
  }

  func identityMenuItems() -> [NativeMenuItem] {
    var titles = ["Signed in as \(userLabel)", server.displayName]
    if server.hostLabel != server.displayName { titles.append(server.hostLabel) }
    return titles.map { NativeMenuItem(title: $0, isEnabled: false) {} }
  }

  func signOutMenuItem(locale: Locale, perform: (@MainActor () -> Void)?) -> NativeMenuItem? {
    guard canSignOut, let perform else { return nil }
    return NativeMenuItem(
      title: String(localized: "Sign Out", locale: locale),
      symbol: "rectangle.portrait.and.arrow.right",
      identifier: "auth.sign-out",
      isDestructive: true,
      separatorBefore: true,
      perform: perform)
  }
}

/// The connected state inside the sign-in flow: confirms who is signed in where.
public struct SignedInView: AuthContent {
  private let account: SignedInAccount
  private let actions: AuthActions

  /// Creates the signed-in confirmation view.
  public init(account: SignedInAccount, actions: AuthActions) {
    self.account = account
    self.actions = actions
  }

  /// Shows the connected user and any available sign-out action.
  public func render(in view: AuthView) {
    view.heading(
      "Signed in", icon: "checkmark.circle",
      subtitle: "You\u{2019}re connected to \(account.server.displayName).",
      identifier: "auth.signed-in")
    AccountChip(account: account, actions: actions).add(to: view)
    if account.canSignOut {
      view.buttons([
        AuthButton(title: "Sign Out", identifier: "auth.sign-out-button", action: actions.signOut)
      ])
    }
  }
}
