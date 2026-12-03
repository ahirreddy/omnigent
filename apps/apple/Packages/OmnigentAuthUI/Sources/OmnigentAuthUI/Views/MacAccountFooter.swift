#if os(macOS)
  import AppKit
  import SwiftUI

  /// The account menu at the foot of the Mac sidebar.
  struct MacAccountFooter: NSViewRepresentable {
    let account: SignedInAccount
    let signOut: (@MainActor () -> Void)?

    func makeNSView(context: Context) -> MacAccountFooterButton {
      MacAccountFooterButton(frame: .zero, pullsDown: true)
    }

    func updateNSView(_ button: MacAccountFooterButton, context: Context) {
      button.show(account, signOut: signOut, environment: context.environment)
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize, nsView: MacAccountFooterButton, context: Context
    )
      -> CGSize?
    {
      CGSize(width: proposal.width ?? nsView.fittingSize.width, height: nsView.rowHeight)
    }
  }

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
    private var initial = NSAttributedString()
    private var account: SignedInAccount?
    private var signOut: (@MainActor () -> Void)?
    private var locale = Locale.current
    private var rightToLeft = false
    private var tracking: NSTrackingArea?
    private var hovered = false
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
      setAccessibilityIdentifier("auth.account-chip")
      cell?.setAccessibilityIdentifier("auth.account-chip")
      NotificationCenter.default.addObserver(
        self, selector: #selector(prepareMenu),
        name: NSPopUpButton.willPopUpNotification, object: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private var tint = NSColor.controlAccentColor

    func show(
      _ value: SignedInAccount, signOut: (@MainActor () -> Void)?, environment: EnvironmentValues
    ) {
      let previousSignOut = self.signOut != nil
      self.signOut = signOut
      if isEnabled != environment.isEnabled { isEnabled = environment.isEnabled }
      let rtl = environment.layoutDirection == .rightToLeft
      let directionChanged = rtl != rightToLeft
      rightToLeft = rtl
      let accent = NSColor(Color(Color.accentColor.resolve(in: environment)))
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
      setAccessibilityLabel(label)
      cell?.setAccessibilityLabel(label)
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
      caption.frame = CGRect(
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
      if hovered || isHighlighted {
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
      guard let account else { return }
      let contents = NSMenu()
      contents.autoenablesItems = false
      contents.addItem(withTitle: "", action: nil, keyEquivalent: "")
      let identity = account.server
      var titles = ["Signed in as \(account.userLabel)", identity.displayName]
      if identity.hostLabel != identity.displayName { titles.append(identity.hostLabel) }
      for title in titles {
        contents.addItem(withTitle: title, action: nil, keyEquivalent: "").isEnabled = false
      }
      if account.canSignOut, signOut != nil {
        contents.addItem(.separator())
        let item = contents.addItem(
          withTitle: String(localized: "Sign Out", locale: locale),
          action: #selector(chooseSignOut(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = account
        item.image = NSImage(
          systemSymbolName: "rectangle.portrait.and.arrow.right", accessibilityDescription: nil)
        item.setAccessibilityIdentifier("auth.sign-out")
      }
      menu = contents
    }

    @objc private func chooseSignOut(_ sender: NSMenuItem) {
      guard isEnabled, let account, account.canSignOut,
        sender.representedObject as? SignedInAccount == account
      else { return }
      signOut?()
    }
  }
#endif
