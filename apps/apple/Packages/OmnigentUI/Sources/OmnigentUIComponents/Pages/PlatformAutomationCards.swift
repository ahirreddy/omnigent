import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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
  private var actions = AutomationCardActions()
  private var isHovered = false
  var rightToLeft = false

  static var titleFont: NativeFont { .preferredFont(forTextStyle: .headline) }
  static var detailFont: NativeFont { .preferredFont(forTextStyle: .subheadline) }
  static var pausedFont: NativeFont {
    platformValue(
      mac: .systemFont(ofSize: 11, weight: .medium), ios: .preferredFont(forTextStyle: .caption1))
  }
  static var height: CGFloat {
    max(Theme.Control.target, titleFont.lineHeight + Theme.Spacing.tiny + detailFont.lineHeight)
      + 2 * Theme.Spacing.medium
  }

  init(frame: CGRect = .zero) {
    super.init(style: .popover, cornerRadius: AutomationStyle.cardRadius)
    if frame != .zero { self.frame = frame }
    hoverOverlay.setInteractionEnabled(false)
    hoverOverlay.isHidden = true
    contentView.addSubview(hoverOverlay)
    configurePlatform()
    for child in [title, detail, menuButton] as [NativeView] { contentView.addSubview(child) }
    let menuTitle = String(localized: "Actions")
    menuButton.show(menuTitle, symbol: "ellipsis.circle", iconOnly: true, help: menuTitle)
    menuButton.items = { [weak self] in self?.menuItems() ?? [] }
    let failure = String(localized: "Last run failed")
    warning.setToolTip(failure)
    warning.configureAccessibility(label: failure, role: .image, isElement: true)
    paused.align(.center)
    attachContextMenu { [weak self] in self?.menuItems() ?? [] }
    hoverTracker = onHover { [weak self] in self?.applyHover($0) }
    onAppearanceChange { [weak self] in self?.applyColors() }
    applyColors()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(row: AutomationRow, actions: AutomationCardActions, rightToLeft: Bool) {
    self.actions = actions
    let changed = self.row != row || self.rightToLeft != rightToLeft
    syncPrimaryAccess(row: row)
    guard changed else { return }
    (self.row, self.rightToLeft) = (row, rightToLeft)
    let alignment: NSTextAlignment = rightToLeft ? .right : .left
    title.align(alignment)
    detail.align(alignment)
    (title.value, detail.value) = (row.name, row.subtitle)
    title.configureAccessibility(label: row.name)
    detail.identify("automation-schedule-\(row.id)")
    warning.identify("automation-failed-\(row.id)")
    paused.identify("automation-paused-\(row.id)")
    menuButton.identify(
      "automation-menu-\(row.id)", label: String(localized: "Actions for \(row.name)"))
    menuButton.isEnabled = !row.isBusy
    syncPlatformRow(row)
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
    return actions.menuItems(for: row)
  }
  private func applyHover(_ hovered: Bool) {
    guard isHovered != hovered else { return }
    (isHovered, hoverOverlay.isHidden) = (hovered, !hovered)
    applyColors()
  }
  private func applyColors() {
    menuButton.setButtonTint(isHovered ? .primaryLabel : .secondaryLabel)
    let hoverTint = platformValue(
      mac: NativeColor.quaternaryFill.withAlphaComponent(0.05), ios: .quaternaryFill)
    hoverOverlay.setSurface(background: hoverTint, cornerRadius: AutomationStyle.cardRadius)
    effectView.setSurface(
      border: .separator, borderWidth: 0.5, cornerRadius: AutomationStyle.cardRadius)
    let pillRadius = max(6, ceil(paused.intrinsicContentSize.height) / 2)
    paused.setSurface(background: .quaternaryFill, cornerRadius: pillRadius)
  }

  override func arrange(in rect: CGRect) {
    super.arrange(in: rect)
    let area = contentView.bounds
    hoverOverlay.place(in: area)
    let target = Theme.Control.target
    let gap = Theme.Spacing.small
    let leading = Theme.Spacing.large
    var trailing = max(0, area.width - gap - target)
    func place(
      _ view: NativeView, _ start: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat
    ) {
      view.place(
        x: rightToLeft ? area.width - start - width : start, y: top, width: width, height: height)
    }
    place(menuButton, trailing, (area.height - target) / 2, target, target)
    placePrimaryTarget(width: trailing, height: area.height, using: place)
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
    let labelInset: CGFloat = platformValue(mac: 2, ios: 0)
    let nameWidth = min(title.lineWidth, max(0, available - marks + labelInset))
    let textStart = leading - labelInset
    place(title, textStart, titleTop, nameWidth, titleHeight)
    var markX = textStart + nameWidth + gap
    if warningWidth > 0 {
      place(warning, markX, titleTop, warningWidth, titleHeight)
      markX += gap + warningWidth
    }
    if badgeWidth > 0 {
      let badgeH = ceil(paused.intrinsicContentSize.height)
      place(paused, markX, titleTop + floor((titleHeight - badgeH) / 2), badgeWidth, badgeH)
    }
    place(detail, textStart, titleTop + titleHeight + Theme.Spacing.tiny, available, detailHeight)
  }

  #if os(macOS)
    private func configurePlatform() {
      focusRingType = .exterior
      configureAccessibility(role: .group, isElement: true)
      menuButton.symbolConfiguration = .init(pointSize: 15, weight: .regular)
      menuButton.setAccessibilityRole(.popUpButton)
    }
    private func syncPrimaryAccess(row: AutomationRow) {}
    private func syncPlatformRow(_ row: AutomationRow) {
      detail.cell?.setAccessibilityIdentifier("automation-schedule-\(row.id)")
      paused.cell?.setAccessibilityIdentifier("automation-paused-\(row.id)")
      identify("automation-\(row.id)", label: row.name)
    }
    private func placePrimaryTarget(
      width: CGFloat, height: CGFloat,
      using place: (NativeView, CGFloat, CGFloat, CGFloat, CGFloat) -> Void
    ) {}
    override var acceptsFirstResponder: Bool { primaryAction != nil }
    override func accessibilityPerformPress() -> Bool { invokePrimary() }
    override var focusRingMaskBounds: NSRect { bounds }
    override func hitTest(_ point: NSPoint) -> NSView? {
      guard let hit = super.hitTest(point) else { return nil }
      return hit === menuButton || hit.isDescendant(of: menuButton) ? hit : self
    }
    override func mouseDown(with event: NSEvent) { if acceptsFirstResponder { focusKeyboard() } }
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
    override func drawFocusRingMask() {
      NSBezierPath(
        roundedRect: bounds, xRadius: AutomationStyle.cardRadius,
        yRadius: AutomationStyle.cardRadius
      ).fill()
    }
  #else
    private let primaryButton = AutomationCardOpenButton(type: .custom)
    private lazy var editTap: UITapGestureRecognizer = {
      let tap = UITapGestureRecognizer(target: self, action: #selector(triggerEdit))
      (tap.numberOfTapsRequired, tap.cancelsTouchesInView) = (2, false)
      return tap
    }()
    private func configurePlatform() {
      primaryButton.addTarget(self, action: #selector(triggerOpen), for: .primaryActionTriggered)
      primaryButton.activate = { [weak self] in self?.invokePrimary() ?? false }
      primaryButton.addGestureRecognizer(editTap)
      (primaryButton.isPointerInteractionEnabled, menuButton.isPointerInteractionEnabled) = (
        true, true
      )
      title.configureAccessibility(isElement: false)
      contentView.addSubview(primaryButton)
    }
    private func syncPrimaryAccess(row: AutomationRow) {
      let enabled = actions.open != nil || (!row.isReadOnly && actions.edit != nil)
      (primaryButton.isEnabled, primaryButton.accessibilityTraits) = (
        enabled, enabled ? .button : .staticText
      )
      editTap.isEnabled = actions.open == nil && !row.isReadOnly && actions.edit != nil
    }
    private func syncPlatformRow(_ row: AutomationRow) {
      primaryButton.identify("automation-\(row.id)", label: row.name)
      var elements: [NativeView] = [primaryButton]
      if row.lastRunFailed { elements.append(warning) }
      if row.isPaused { elements.append(paused) }
      setAccessibleElements(elements + [detail, menuButton])
    }
    private func placePrimaryTarget(
      width: CGFloat, height: CGFloat,
      using place: (NativeView, CGFloat, CGFloat, CGFloat, CGFloat) -> Void
    ) { place(primaryButton, 0, 0, max(0, width), height) }
    @objc private func triggerOpen() { actions.open?() }
    @objc private func triggerEdit() {
      if actions.open == nil, row?.isReadOnly == false { actions.edit?() }
    }
  #endif
}

#if os(macOS)
  typealias MacAutomationCard = AutomationCardView
#else
  private final class AutomationCardOpenButton: UIButton {
    var activate: (() -> Bool)?
    override func accessibilityActivate() -> Bool { activate?() ?? false }
  }
#endif
