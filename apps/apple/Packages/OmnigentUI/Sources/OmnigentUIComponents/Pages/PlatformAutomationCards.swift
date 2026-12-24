import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

#if os(macOS)
  typealias MacAutomationCard = AutomationCardView
#endif

/// Cross-platform retained automation card built on ``NativeBlurSurface``, ``NativeMenuButton``,
/// ``NativeSpinner``, and ``NativeView/onHover(_:)``.
final class AutomationCardView: NativeBlurSurface {
  let title = NativeLabel(font: AutomationCardView.titleFont, lines: 1)
  let detail = NativeLabel(font: AutomationCardView.detailFont, secondary: true, lines: 1)
  let menuButton = NativeMenuButton()
  let warning = NativeIcon(
    symbol: "exclamationmark.triangle.fill", pointSize: 10, tintColor: .systemRed)
  let paused = NativeLabel(
    String(localized: "Paused"), font: AutomationCardView.pausedFont, secondary: true, lines: 1)
  let activity = NativeSpinner(size: .small, spinning: false)

  private let hoverOverlay = NativeView(frame: .zero)
  private var hoverTracker: NativeHoverTracker?
  private var row: AutomationRow?
  private var actions = AutomationRowView.Actions()
  private var isHovered = false
  var rightToLeft = false

  #if os(iOS)
    private let primaryButton = AutomationCardOpenButton(type: .custom)
    private lazy var editTap: UITapGestureRecognizer = {
      let tap = UITapGestureRecognizer(target: self, action: #selector(triggerEdit))
      tap.numberOfTapsRequired = 2
      tap.cancelsTouchesInView = false
      return tap
    }()
  #endif

  static var titleFont: NativeFont { .preferredFont(forTextStyle: .headline) }
  static var detailFont: NativeFont { .preferredFont(forTextStyle: .subheadline) }
  static var pausedFont: NativeFont {
    #if os(macOS)
      .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
    #else
      .preferredFont(forTextStyle: .caption1)
    #endif
  }

  static var height: CGFloat {
    let lines = titleFont.lineHeight + Theme.Spacing.tiny + detailFont.lineHeight
    return max(Theme.Control.target, lines) + 2 * Theme.Spacing.medium
  }

  init(frame: CGRect = .zero) {
    super.init(style: .popover, cornerRadius: AutomationStyle.cardRadius)
    if frame != .zero { self.frame = frame }
    #if os(macOS)
      focusRingType = .exterior
      configureAccessibility(role: .group, isElement: true)
    #else
      hoverOverlay.isUserInteractionEnabled = false
      primaryButton.addTarget(self, action: #selector(triggerOpen), for: .primaryActionTriggered)
      primaryButton.activate = { [weak self] in self?.invokePrimary() ?? false }
      primaryButton.addGestureRecognizer(editTap)
      primaryButton.isPointerInteractionEnabled = true
      title.configureAccessibility(isElement: false)
      registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) {
        (view: Self, _: UITraitCollection) in view.applyColors()
      }
    #endif

    hoverOverlay.isHidden = true
    contentView.addSubview(hoverOverlay)
    #if os(iOS)
      contentView.addSubview(primaryButton)
    #endif
    contentView.addSubview(title)
    contentView.addSubview(detail)

    menuButton.show(
      String(localized: "Actions"), symbol: "ellipsis.circle", iconOnly: true,
      help: String(localized: "Actions"))
    menuButton.items = { [weak self] in self?.menuItems() ?? [] }
    #if os(macOS)
      menuButton.symbolConfiguration = .init(pointSize: 15, weight: .regular)
      menuButton.setAccessibilityRole(.popUpButton)
    #else
      menuButton.isPointerInteractionEnabled = true
    #endif
    contentView.addSubview(menuButton)

    let failure = String(localized: "Last run failed")
    warning.setToolTip(failure)
    warning.configureAccessibility(label: failure, role: .image, isElement: true)
    paused.align(.center)

    attachContextMenu { [weak self] in self?.menuItems() ?? [] }
    hoverTracker = onHover { [weak self] hovered in self?.applyHover(hovered) }
    applyColors()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(row: AutomationRow, actions: AutomationRowView.Actions, rightToLeft: Bool) {
    self.actions = actions
    let changed = self.row != row || self.rightToLeft != rightToLeft
    #if os(iOS)
      let primaryEnabled = actions.open != nil || (!row.isReadOnly && actions.edit != nil)
      primaryButton.isEnabled = primaryEnabled
      primaryButton.accessibilityTraits = primaryEnabled ? .button : .staticText
      editTap.isEnabled = actions.open == nil && !row.isReadOnly && actions.edit != nil
    #endif
    guard changed else { return }
    self.row = row
    self.rightToLeft = rightToLeft

    let alignment: NSTextAlignment = rightToLeft ? .right : .left
    title.align(alignment)
    detail.align(alignment)
    title.value = row.name
    detail.value = row.subtitle
    title.configureAccessibility(label: row.name)
    detail.identify("automation-schedule-\(row.id)")
    warning.identify("automation-failed-\(row.id)")
    paused.identify("automation-paused-\(row.id)")
    let menuLabel = String(localized: "Actions for \(row.name)")
    menuButton.identify("automation-menu-\(row.id)", label: menuLabel)
    menuButton.isEnabled = !row.isBusy

    #if os(macOS)
      detail.cell?.setAccessibilityIdentifier("automation-schedule-\(row.id)")
      paused.cell?.setAccessibilityIdentifier("automation-paused-\(row.id)")
      identify("automation-\(row.id)", label: row.name)
    #else
      primaryButton.identify("automation-\(row.id)", label: row.name)
      var elements: [UIView] = [primaryButton]
      if row.lastRunFailed { elements.append(warning) }
      if row.isPaused { elements.append(paused) }
      accessibilityElements = elements + [detail, menuButton]
    #endif

    contentView.display(warning, when: row.lastRunFailed)
    contentView.display(paused, when: row.isPaused)
    contentView.display(activity, when: row.isBusy)
    activity.isSpinning = row.isBusy
    requestLayout()
  }

  private var primaryAction: (@MainActor () -> Void)? {
    actions.open ?? (row?.isReadOnly == false ? actions.edit : nil)
  }

  @discardableResult
  private func invokePrimary() -> Bool {
    guard let primaryAction else { return false }
    primaryAction()
    return true
  }

  private func menuItems() -> [NativeMenuItem] {
    guard let row, !row.isBusy else { return [] }
    return actions.commands(for: row).map { command in
      NativeMenuItem(
        title: String(localized: String.LocalizationValue(command.title)),
        symbol: command.symbol,
        identifier: "automation-\(command.id)",
        isEnabled: command.perform != nil,
        isDestructive: command.destructive,
        help: command.reason,
        separatorBefore: command.destructive,
        perform: { command.perform?() })
    }
  }

  private func applyHover(_ hovered: Bool) {
    guard isHovered != hovered else { return }
    isHovered = hovered
    hoverOverlay.isHidden = !hovered
    applyColors()
  }

  private func applyColors() {
    let menuTint: NativeColor = isHovered ? .primaryLabel : .secondaryLabel
    #if os(macOS)
      menuButton.contentTintColor = menuTint
      let hoverTint = NativeColor.quaternaryFill.withAlphaComponent(0.05)
    #else
      menuButton.tintColor = menuTint
      let hoverTint = NativeColor.quaternaryFill
    #endif
    hoverOverlay.setSurface(background: hoverTint, cornerRadius: AutomationStyle.cardRadius)
    effectView.setSurface(
      border: .separator, borderWidth: 0.5, cornerRadius: AutomationStyle.cardRadius)
    paused.setSurface(
      background: .quaternaryFill, cornerRadius: max(6, ceil(paused.intrinsicContentSize.height) / 2))
  }

  override func arrange(in rect: CGRect) {
    super.arrange(in: rect)
    let area = contentView.bounds
    hoverOverlay.place(in: area)

    let target = Theme.Control.target
    let gap = Theme.Spacing.small
    let leading = Theme.Spacing.large
    var trailing = max(0, area.width - gap - target)

    func place(_ view: NativeView, _ start: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat) {
      view.place(
        x: rightToLeft ? area.width - start - width : start, y: top, width: width, height: height)
    }

    place(menuButton, trailing, (area.height - target) / 2, target, target)
    #if os(iOS)
      place(primaryButton, 0, 0, max(0, trailing), area.height)
    #endif
    if row?.isBusy == true {
      let size = activity.intrinsicContentSize
      trailing -= size.width + Theme.Spacing.medium
      place(activity, trailing, (area.height - size.height) / 2, size.width, size.height)
    }

    let available = max(0, trailing - Theme.Spacing.medium - leading)
    let titleHeight = Self.titleFont.lineHeight
    let detailHeight = Self.detailFont.lineHeight
    let titleTop = floor((area.height - titleHeight - Theme.Spacing.tiny - detailHeight) / 2)
    let badgeWidth = row?.isPaused == true ? paused.lineWidth + 12 : 0
    let warningWidth: CGFloat = row?.lastRunFailed == true ? 13 : 0
    let marks =
      (badgeWidth > 0 ? badgeWidth + gap : 0) + (warningWidth > 0 ? warningWidth + gap : 0)
    #if os(macOS)
      let labelInset: CGFloat = 2
    #else
      let labelInset: CGFloat = 0
    #endif
    let nameWidth = min(title.lineWidth, max(0, available - marks + labelInset))
    let textStart = leading - labelInset
    place(title, textStart, titleTop, nameWidth, titleHeight)
    var markX = textStart + nameWidth + gap
    if warningWidth > 0 {
      place(warning, markX, titleTop, warningWidth, titleHeight)
      markX += gap + warningWidth
    }
    if badgeWidth > 0 {
      let badgeHeight = ceil(paused.intrinsicContentSize.height)
      place(paused, markX, titleTop + floor((titleHeight - badgeHeight) / 2), badgeWidth, badgeHeight)
    }
    place(detail, textStart, titleTop + titleHeight + Theme.Spacing.tiny, available, detailHeight)
  }

  #if os(macOS)
    override var acceptsFirstResponder: Bool { primaryAction != nil }

    override func accessibilityPerformPress() -> Bool { invokePrimary() }

    override func hitTest(_ point: NSPoint) -> NSView? {
      guard let hit = super.hitTest(point) else { return nil }
      return hit === menuButton || hit.isDescendant(of: menuButton) ? hit : self
    }

    override func mouseDown(with event: NSEvent) {
      if acceptsFirstResponder { unsafe window?.makeFirstResponder(self) }
    }

    override func mouseUp(with event: NSEvent) {
      guard event.clickCount == (actions.open == nil ? 2 : 1),
        bounds.contains(convert(event.locationInWindow, from: nil))
      else { return }
      _ = invokePrimary()
    }

    override func keyDown(with event: NSEvent) {
      if event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
        [36, 49, 76].contains(event.keyCode), invokePrimary()
      {
        return
      }
      super.keyDown(with: event)
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      applyColors()
    }

    override var focusRingMaskBounds: NSRect { bounds }

    override func drawFocusRingMask() {
      NSBezierPath(
        roundedRect: bounds, xRadius: AutomationStyle.cardRadius,
        yRadius: AutomationStyle.cardRadius
      ).fill()
    }
  #else
    @objc private func triggerOpen() { actions.open?() }

    @objc private func triggerEdit() {
      guard actions.open == nil, row?.isReadOnly == false else { return }
      actions.edit?()
    }
  #endif
}

#if os(iOS)
  private final class AutomationCardOpenButton: UIButton {
    var activate: (() -> Bool)?
    override func accessibilityActivate() -> Bool { activate?() ?? false }
  }
#endif
