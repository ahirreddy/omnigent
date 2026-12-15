#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The signed-in account as a compact chip, or as the row at the foot of the sidebar. Its menu
/// names the account and server and offers Sign Out.
public struct AccountChip: AuthContent {
  /// How the account draws.
  public enum Style: Sendable {
    /// A capsule at its own size.
    case chip
    /// A row as wide as the sidebar, at its foot.
    case sidebarFooter
  }

  private let account: SignedInAccount
  private let style: Style
  private let signOut: (@MainActor () -> Void)?

  /// Creates the chip.
  /// - Parameters:
  ///   - account: The connected account.
  ///   - actions: The store's actions.
  public init(account: SignedInAccount, actions: AuthActions) {
    self.init(account: account, style: .chip, signOut: actions.signOut)
  }

  /// Creates the account in a style.
  /// - Parameters:
  ///   - account: The connected account.
  ///   - style: A chip or the sidebar's footer row.
  ///   - signOut: Signs out; `nil` leaves Sign Out out of the menu.
  public init(account: SignedInAccount, style: Style, signOut: (@MainActor () -> Void)?) {
    self.account = account
    self.style = style
    self.signOut = signOut
  }

  /// Presents the menu at its natural width or across the sidebar footer.
  public func render(in view: AuthView) {
    let button = add(to: view)
    if style == .chip { view.preferredWidth = button.chipWidth }
  }

  @discardableResult
  func add(to view: AuthView) -> AccountMenu {
    let button = view.row("account", make: { AccountMenu() }, height: { $0.height(at: $1) })
    button.show(account, chip: style == .chip, signOut: signOut, host: view)
    return button
  }
}

final class AccountMenu: AuthSurface {
  #if os(macOS)
    private let button = MacAccountFooterButton(frame: .zero, pullsDown: true)
  #else
    private let button = MobileAccountButton()
  #endif
  private var rtl = false
  var chipWidth: CGFloat { button.chipWidth }

  func show(_ value: SignedInAccount, chip: Bool, signOut: (@MainActor () -> Void)?, host: AuthView)
  {
    if subviews.isEmpty { addSubview(button) }
    rtl = host.context.rtl
    button.chip = chip
    button.show(value, signOut: signOut, environment: host.context)
    requestLayout()
  }

  func height(at width: CGFloat) -> CGFloat { button.rowHeight }

  #if os(macOS)
    override func layout() {
      super.layout()
      arrange()
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      arrange()
    }
  #endif

  private func arrange() {
    let width = button.chip ? min(bounds.width, chipWidth) : bounds.width
    button.frame = CGRect(
      x: rtl ? bounds.width - width : 0, y: 0, width: width, height: bounds.height)
  }
}

extension SignedInAccount {
  var avatarInitial: String {
    let first = userLabel.first { $0.isLetter || $0.isNumber }
    return first.map { String($0).uppercased() } ?? "?"
  }
}

/// The connected state inside the sign-in flow: confirms who is signed in where.
public struct SignedInView: AuthContent {
  private let account: SignedInAccount
  private let actions: AuthActions

  /// Creates the view.
  /// - Parameters:
  ///   - account: The connected account.
  ///   - actions: The store's actions.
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

#if os(iOS)
  private final class MobileAccountButton: UIButton {
    var chip = false
    private var account: SignedInAccount?
    private var signOut: (@MainActor () -> Void)?
    private let initial = UILabel()
    private let name = UILabel()
    private let server = UILabel()
    private let symbol = UIImageView(image: UIImage(systemName: "chevron.up.chevron.down"))
    private var rtl = false
    private var avatar: CGFloat { max(22, ceil(initial.font.lineHeight) + 2) }
    var chipWidth: CGFloat {
      ceil(max(name.intrinsicContentSize.width, server.intrinsicContentSize.width)) + avatar + 54
    }
    var rowHeight: CGFloat { max(44, ceil(name.font.lineHeight + server.font.lineHeight) + 12) }

    override init(frame: CGRect) {
      super.init(frame: frame)
      showsMenuAsPrimaryAction = true
      isPointerInteractionEnabled = true
      initial.clipsToBounds = true
      initial.textColor = .white
      initial.textAlignment = .center
      server.textColor = .secondaryLabel
      symbol.tintColor = .secondaryLabel
      symbol.contentMode = .scaleAspectFit
      for control in [initial, name, server, symbol] as [UIView] {
        control.isAccessibilityElement = false
        addSubview(control)
      }
      accessibilityIdentifier = "auth.account-chip"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ value: SignedInAccount, signOut: (@MainActor () -> Void)?, environment: AuthLayout)
    {
      account = value
      self.signOut = signOut
      rtl = environment.rtl
      isEnabled = environment.isEnabled
      backgroundColor = chip ? .secondarySystemBackground : .clear
      initial.font = .preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection)
      initial.text = value.avatarInitial
      name.text = value.userLabel
      name.font = .preferredFont(forTextStyle: .callout, compatibleWith: traitCollection)
      name.textAlignment = rtl ? .right : .left
      server.text = value.server.displayName
      server.font = .preferredFont(forTextStyle: .caption2, compatibleWith: traitCollection)
      server.textAlignment = name.textAlignment
      accessibilityLabel = "Account: \(value.userLabel) on \(value.server.displayName)"
      toolTip = "\(value.userLabel) on \(value.server.displayName)"
      let canSignOut = value.canSignOut && signOut != nil
      accessibilityHint = canSignOut ? "Shows the account menu with Sign Out" : nil
      var titles = ["Signed in as \(value.userLabel)", value.server.displayName]
      if value.server.hostLabel != value.server.displayName {
        titles.append(value.server.hostLabel)
      }
      let identity = titles.map { UIAction(title: $0, attributes: .disabled) { _ in } }
      var items: [UIMenuElement] = [UIMenu(options: .displayInline, children: identity)]
      if canSignOut {
        let item = UIAction(
          title: "Sign Out", image: UIImage(systemName: "rectangle.portrait.and.arrow.right"),
          attributes: .destructive
        ) { [weak self] _ in
          guard let self, account == value, isEnabled else { return }
          self.signOut?()
        }
        item.accessibilityIdentifier = "auth.sign-out"
        items.append(item)
      }
      menu = UIMenu(children: items)
      setNeedsLayout()
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      layer.cornerRadius = chip ? bounds.midY : 8
      layer.borderWidth = chip ? 0.5 : 0
      layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
      initial.backgroundColor = tintColor
      initial.layer.cornerRadius = avatar / 2
      initial.frame = CGRect(
        x: rtl ? bounds.width - avatar - 8 : 8, y: bounds.midY - avatar / 2, width: avatar,
        height: avatar)
      symbol.frame = CGRect(
        x: rtl ? 8 : bounds.width - 24, y: bounds.midY - 10, width: 16, height: 20)
      let left: CGFloat = rtl ? 32 : 16 + avatar
      let width = max(0, bounds.width - 48 - avatar)
      name.frame = CGRect(x: left, y: 6, width: width, height: name.font.lineHeight)
      server.frame = CGRect(
        x: left, y: name.frame.maxY, width: width, height: server.font.lineHeight)
    }
  }
#endif
