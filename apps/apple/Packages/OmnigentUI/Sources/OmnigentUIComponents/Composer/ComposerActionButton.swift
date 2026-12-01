import SwiftUI

#if os(macOS)
  import AppKit
  typealias ComposerPlatformButton = MacPressButton
#else
  import UIKit
  typealias ComposerPlatformButton = UIButton
#endif

final class ComposerActionButton: ComposerPlatformButton {
  private var face: ComposerActionFace?
  private var faceStyle: ComposerActionAppearance?
  private var press: (() -> Void)?
  private var choose: ((ComposerSendIntent) -> Void)?
  #if os(macOS)
    private var progress: NSProgressIndicator?
  #else
    private var progress: UIActivityIndicatorView?
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      setAccessibilityElement(true)
      setAccessibilityRole(.button)
      title = ""
      isBordered = false
      imagePosition = .imageOnly
      target = self
      action = #selector(activate)
    #else
      isOpaque = false
      addTarget(self, action: #selector(activate), for: .primaryActionTriggered)
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func update(
    _ next: ComposerActionFace, environment: EnvironmentValues,
    press: @escaping () -> Void, choose: @escaping (ComposerSendIntent) -> Void
  ) {
    self.press = press
    self.choose = choose
    let style = ComposerActionAppearance(face: next, environment: environment)
    let enabled = next.enabled && environment.isEnabled
    #if os(macOS)
      if face?.kind != next.kind { cancelPress() }
    #endif
    if isEnabled != enabled { isEnabled = enabled }
    guard face != next || faceStyle != style else { return }
    let menuChanged = face?.alternative != next.alternative
    face = next
    faceStyle = style
    updateSymbol(next, style: style)
    updateProgress(next.busy && !style.reducedMotion)
    if menuChanged { updateAlternative(next.alternative) }
    #if os(macOS)
      setAccessibilityLabel(next.title)
      setAccessibilityIdentifier(next.identifier)
      setAccessibilityValue(next.value)
      setAccessibilityHelp(next.hint ?? next.help)
      toolTip = next.help
      needsDisplay = true
      needsLayout = true
    #else
      accessibilityLabel = next.title
      accessibilityIdentifier = next.identifier
      accessibilityValue = next.value
      accessibilityHint = next.hint ?? next.help
      toolTip = next.help
      setNeedsDisplay()
      setNeedsLayout()
    #endif
  }

  @objc private func activate() {
    guard isEnabled else { return }
    press?()
  }

  private func select(_ item: ComposerActionFace.Alternative) -> Bool {
    guard isEnabled, item.enabled, face?.alternative == item else { return false }
    choose?(item.intent)
    return true
  }

  private func updateSymbol(_ face: ComposerActionFace, style: ComposerActionAppearance) {
    let name = face.busy ? "hourglass" : face.symbol
    let showsSymbol = !face.busy || style.reducedMotion
    #if os(macOS)
      let config = NSImage.SymbolConfiguration(
        pointSize: style.pointSize, weight: face.isStop ? .bold : .semibold)
      image =
        showsSymbol
        ? NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(
          config) : nil
      contentTintColor = NSColor(Color(style.ink))
    #else
      let config = UIImage.SymbolConfiguration(
        pointSize: style.pointSize, weight: face.isStop ? .bold : .semibold)
      setImage(
        showsSymbol ? UIImage(systemName: name, withConfiguration: config) : nil, for: .normal)
      tintColor = UIColor(Color(style.ink))
    #endif
  }

  private func updateProgress(_ busy: Bool) {
    guard busy else {
      progress?.removeFromSuperview()
      progress = nil
      return
    }
    if progress == nil {
      #if os(macOS)
        let indicator = NSProgressIndicator()
        indicator.style = .spinning
        indicator.controlSize = .small
        indicator.setAccessibilityElement(false)
      #else
        let indicator = UIActivityIndicatorView(style: .medium)
        indicator.isUserInteractionEnabled = false
        indicator.isAccessibilityElement = false
      #endif
      progress = indicator
      addSubview(indicator)
    }
    #if os(iOS)
      progress?.color = tintColor
    #endif
    animateProgress()
  }

  private func animateProgress() {
    #if os(macOS)
      if unsafe window != nil {
        progress?.startAnimation(nil)
      } else {
        progress?.stopAnimation(nil)
      }
    #else
      if window != nil { progress?.startAnimating() } else { progress?.stopAnimating() }
    #endif
  }

  private func layoutProgress() {
    guard let progress else { return }
    let size = progress.intrinsicContentSize
    progress.frame = CGRect(
      x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width,
      height: size.height)
  }

  #if os(macOS)
    override func draw(_ dirtyRect: NSRect) {
      if let faceStyle {
        NSColor(Color(faceStyle.fill)).setFill()
        NSBezierPath(
          roundedRect: faceStyle.rect(in: bounds), xRadius: faceStyle.radius,
          yRadius: faceStyle.radius
        ).fill()
      }
      super.draw(dirtyRect)
    }

    override func layout() {
      super.layout()
      layoutProgress()
    }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      animateProgress()
    }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    private func updateAlternative(_ alternative: ComposerActionFace.Alternative?) {
      guard let alternative else {
        menu = nil
        setAccessibilityCustomActions(nil)
        return
      }
      let item = NSMenuItem(
        title: alternative.title, action: #selector(menuSelected(_:)), keyEquivalent: "")
      item.target = self
      item.isEnabled = alternative.enabled
      let choices = NSMenu()
      choices.autoenablesItems = false
      choices.addItem(item)
      choices.addItem(withTitle: "Option-Command-Return", action: nil, keyEquivalent: "")
        .isEnabled = false
      menu = choices
      let action = NSAccessibilityCustomAction(name: alternative.title) { [weak self] in
        self?.select(alternative) == true
      }
      setAccessibilityCustomActions(alternative.enabled ? [action] : nil)
    }

    @objc private func menuSelected(_ item: NSMenuItem) {
      guard item === menu?.items.first, let alternative = face?.alternative else { return }
      _ = select(alternative)
    }
  #else
    override func draw(_ rect: CGRect) {
      if let faceStyle {
        UIColor(Color(faceStyle.fill)).setFill()
        UIBezierPath(roundedRect: faceStyle.rect(in: bounds), cornerRadius: faceStyle.radius)
          .fill()
      }
      super.draw(rect)
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      layoutProgress()
    }
    override func didMoveToWindow() {
      super.didMoveToWindow()
      animateProgress()
    }

    private func updateAlternative(_ alternative: ComposerActionFace.Alternative?) {
      guard let alternative else {
        menu = nil
        accessibilityCustomActions = nil
        return
      }
      let action = UIAction(
        title: alternative.title, subtitle: "Option-Command-Return",
        attributes: alternative.enabled ? [] : [.disabled]
      ) { [weak self] _ in
        _ = self?.select(alternative)
      }
      menu = UIMenu(children: [action])
      showsMenuAsPrimaryAction = false
      let accessible = UIAccessibilityCustomAction(name: alternative.title) { [weak self] _ in
        self?.select(alternative) == true
      }
      accessibilityCustomActions = alternative.enabled ? [accessible] : nil
    }
  #endif
}
