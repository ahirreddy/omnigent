public import OmnigentCoreFFI
import OmnigentPlatform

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
  fileprivate func add(to view: AuthView) -> AccountMenu {
    let button = view.row(
      "account", make: { AccountMenu(frame: .zero) }, height: { $0.height(at: $1) })
    button.show(account, chip: style == .chip, signOut: signOut, host: view)
    return button
  }
}

private final class AccountMenu: NativeLayoutView {
  #if os(macOS)
    private let button = MacAccountFooterButton(frame: .zero, pullsDown: true)
  #else
    private let button = MobileAccountButton()
  #endif
  private var rtl = false
  var chipWidth: CGFloat { button.chipWidth }

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(button)
  }

  func show(_ value: SignedInAccount, chip: Bool, signOut: (@MainActor () -> Void)?, host: AuthView)
  {
    rtl = host.context.rtl
    button.chip = chip
    button.show(value, signOut: signOut, environment: host.context)
    invalidateMeasurement()
  }

  func height(at width: CGFloat) -> CGFloat { button.rowHeight }

  override func arrange(in rect: CGRect) {
    let width = button.chip ? min(rect.width, chipWidth) : rect.width
    button.place(
      x: rtl ? rect.width - width : 0, y: 0, width: width, height: rect.height)
  }
}

private extension SignedInAccount {
  var avatarInitial: String {
    let first = userLabel.first { $0.isLetter || $0.isNumber }
    return first.map { String($0).uppercased() } ?? "?"
  }

  /// Identity headers and optional Sign Out entry shared by desktop and mobile account menus.
  func menuItems(
    locale: Locale = .current, signOut: (@MainActor () -> Void)?
  ) -> (identity: [NativeMenuItem], signOut: NativeMenuItem?) {
    var titles = ["Signed in as \(userLabel)", server.displayName]
    if server.hostLabel != server.displayName { titles.append(server.hostLabel) }
    let identity = titles.map { NativeMenuItem(title: $0, isEnabled: false) {} }
    let action: NativeMenuItem? =
      canSignOut && signOut != nil
      ? NativeMenuItem(
        title: String(localized: "Sign Out", locale: locale),
        symbol: "rectangle.portrait.and.arrow.right",
        identifier: "auth.sign-out",
        isDestructive: true,
        perform: { signOut?() })
      : nil
    return (identity, action)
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

#if os(macOS)
  final class MacAccountFooterButton: NSPopUpButton {
    private let caption = NSTextField(labelWithString: "")
    private let nameFont = NSFont.systemFont(
      ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize, weight: .medium)
    private let detailFont = NSFont.preferredFont(forTextStyle: .caption1)
    private let symbol = NSImage(
      systemSymbolName: "chevron.up.chevron.down", accessibilityDescription: nil)?
      .withSymbolConfiguration(
        .init(
          pointSize: NSFont.preferredFont(forTextStyle: .caption1).pointSize,
          weight: .regular
        ).applying(.init(paletteColors: [.secondaryLabelColor])))
    private(set) var initial = NSAttributedString()
    private var account: SignedInAccount?
    private var signOut: (@MainActor () -> Void)?
    private var locale = Locale.current
    private var rightToLeft = false
    private var tracking: NSTrackingArea?
    private var hovered = false
    var chip = false
    var chipWidth: CGFloat { ceil(caption.attributedStringValue.size().width) + 74 }
    lazy var rowHeight: CGFloat = {
      let measure = NSLayoutManager()
      return max(
        22, measure.defaultLineHeight(for: nameFont) + measure.defaultLineHeight(for: detailFont))
        + 12
    }()

    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }

    override init(frame: NSRect, pullsDown: Bool) {
      super.init(frame: frame, pullsDown: pullsDown)
      isBordered = false
      title = ""
      (cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
      addItem(withTitle: "")
      caption.maximumNumberOfLines = 2
      caption.usesSingleLineMode = false
      caption.setAccessibilityElement(false)
      caption.cell?.setAccessibilityElement(false)
      addSubview(caption)
      identify("auth.account-chip")
      NotificationCenter.default.addObserver(
        self, selector: #selector(prepareMenu),
        name: NSPopUpButton.willPopUpNotification, object: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private var tint = NSColor.controlAccentColor

    func show(
      _ value: SignedInAccount, signOut: (@MainActor () -> Void)?, environment: AuthLayout
    ) {
      let previousSignOut = self.signOut != nil
      self.signOut = signOut
      if isEnabled != environment.isEnabled { isEnabled = environment.isEnabled }
      let rtl = environment.rtl
      let directionChanged = rtl != rightToLeft
      rightToLeft = rtl
      let accent = environment.accent
      if tint != accent {
        tint = accent
        needsDisplay = true
      }
      guard
        account != value || previousSignOut != (signOut != nil) || locale != environment.locale
          || directionChanged
      else { return }
      account = value
      locale = environment.locale
      updateCaption(value)
      let label = String(
        localized: "Account: \(value.userLabel) on \(value.server.displayName)", locale: locale)
      let help =
        value.canSignOut && signOut != nil
        ? String(localized: "Shows the account menu with Sign Out", locale: locale) : ""
      toolTip = "\(value.userLabel) on \(value.server.displayName)"
      identify("auth.account-chip", label: label)
      setAccessibilityHelp(help)
      cell?.setAccessibilityHelp(help)
      needsLayout = true
      needsDisplay = true
    }

    private func updateCaption(_ value: SignedInAccount) {
      let name = NSMutableParagraphStyle()
      name.alignment = rightToLeft ? .right : .left
      name.lineBreakMode = .byTruncatingTail
      let detail = NSMutableParagraphStyle()
      detail.alignment = name.alignment
      detail.lineBreakMode = .byTruncatingMiddle
      let text = NSMutableAttributedString(
        string: value.userLabel + "\n",
        attributes: [.font: nameFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: name])
      text.append(
        NSAttributedString(
          string: value.server.displayName,
          attributes: [
            .font: detailFont, .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: detail,
          ]))
      caption.attributedStringValue = text
      if initial.string != value.avatarInitial {
        initial = NSAttributedString(
          string: value.avatarInitial,
          attributes: [
            .font: NSFont.systemFont(ofSize: detailFont.pointSize, weight: .semibold),
            .foregroundColor: NSColor.white,
          ])
      }
    }

    override func layout() {
      super.layout()
      let left = rightToLeft ? symbolFrame.maxX + 8 : avatarFrame.maxX + 8
      let right = rightToLeft ? avatarFrame.minX - 8 : symbolFrame.minX - 8
      caption.place(
        x: left, y: (bounds.height - rowHeight + 12) / 2,
        width: max(0, right - left), height: rowHeight - 12)
    }

    private var symbolFrame: NSRect {
      let size = symbol?.size ?? .zero
      return CGRect(
        x: rightToLeft ? 8 : bounds.width - 8 - size.width,
        y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
    }

    private var avatarFrame: NSRect {
      NSRect(
        x: rightToLeft ? bounds.width - 30 : 8, y: (bounds.height - 22) / 2, width: 22, height: 22)
    }

    override func draw(_ dirtyRect: NSRect) {
      if chip {
        let shape = NSBezierPath(
          roundedRect: bounds.insetBy(dx: 0.25, dy: 0.25),
          xRadius: rowHeight / 2, yRadius: rowHeight / 2)
        NSColor.controlBackgroundColor.setFill()
        shape.fill()
        shape.lineWidth = 0.5
        NSColor.separatorColor.setStroke()
        shape.stroke()
      } else if hovered || isHighlighted {
        NSColor.tertiarySystemFill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
      }
      tint.setFill()
      NSBezierPath(ovalIn: avatarFrame).fill()
      let size = initial.size()
      initial.draw(
        at: NSPoint(x: avatarFrame.midX - size.width / 2, y: avatarFrame.midY - size.height / 2))
      symbol?.draw(
        in: symbolFrame, from: .zero, operation: .sourceOver,
        fraction: isEnabled ? 1 : 0.5, respectFlipped: true, hints: nil)
      super.draw(dirtyRect)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      guard tracking == nil else { return }
      let area = NSTrackingArea(
        rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
        owner: self, userInfo: nil)
      addTrackingArea(area)
      tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
      super.mouseEntered(with: event)
      hovered = true
      needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
      super.mouseExited(with: event)
      hovered = false
      needsDisplay = true
    }

    @objc private func prepareMenu() {
      guard let captured = account else { return }
      let contents = NSMenu()
      contents.autoenablesItems = false
      contents.addItem(withTitle: "", action: nil, keyEquivalent: "")
      let signOutAction: (@MainActor () -> Void)? = signOut.map { action in
        { @MainActor [weak self] in
          guard let self, self.isEnabled, self.account == captured, captured.canSignOut else {
            return
          }
          action()
        }
      }
      let entries = captured.menuItems(locale: locale, signOut: signOutAction)
      for entry in entries.identity { contents.addItem(entry.makeNSMenuItem()) }
      if let entry = entries.signOut {
        contents.addItem(.separator())
        contents.addItem(entry.makeNSMenuItem())
      }
      menu = contents
    }
  }
#else
  private final class MobileAccountButton: UIButton {
    var chip = false
    private var account: SignedInAccount?
    private var signOut: (@MainActor () -> Void)?
    private let initial = UILabel()
    private let name = UILabel()
    private let server = UILabel()
    private let symbol = NativeIcon(symbol: "chevron.up.chevron.down")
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
      for control in [initial, name, server, symbol] as [UIView] {
        control.isAccessibilityElement = false
        addSubview(control)
      }
      identify("auth.account-chip")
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
      let signOutAction: (@MainActor () -> Void)? = signOut.map { action in
        { @MainActor [weak self] in
          guard let self, self.account == value, self.isEnabled else { return }
          action()
        }
      }
      let entries = value.menuItems(locale: environment.locale, signOut: signOutAction)
      accessibilityHint = entries.signOut != nil ? "Shows the account menu with Sign Out" : nil
      let identity = entries.identity.map {
        UIAction(title: $0.title, attributes: .disabled) { _ in }
      }
      var items: [UIMenuElement] = [UIMenu(options: .displayInline, children: identity)]
      if let entry = entries.signOut {
        let item = UIAction(
          title: entry.title, image: entry.symbol.flatMap(UIImage.init(systemName:)),
          attributes: .destructive
        ) { _ in entry.perform() }
        item.accessibilityIdentifier = entry.identifier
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
      initial.place(
        x: rtl ? bounds.width - avatar - 8 : 8, y: bounds.midY - avatar / 2, width: avatar,
        height: avatar)
      symbol.place(
        x: rtl ? 8 : bounds.width - 24, y: bounds.midY - 10, width: 16, height: 20)
      let left: CGFloat = rtl ? 32 : 16 + avatar
      let width = max(0, bounds.width - 48 - avatar)
      name.place(x: left, y: 6, width: width, height: name.font.lineHeight)
      server.place(x: left, y: name.frame.maxY, width: width, height: server.font.lineHeight)
    }
  }
#endif
