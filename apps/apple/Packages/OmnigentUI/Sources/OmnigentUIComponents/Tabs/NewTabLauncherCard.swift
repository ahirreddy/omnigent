import SwiftUI

#if os(macOS)
  import AppKit
  private typealias LauncherButton = NSButton
  private typealias LauncherImage = NSImageView
  private typealias LauncherChoice = NSButton
#else
  import UIKit
  private typealias LauncherButton = UIButton
  private typealias LauncherImage = UIImageView
  private typealias LauncherChoice = UIButton
#endif

final class NewTabLauncherCard: LoopingPlatformView {
  private let primary = LauncherButton()
  private let symbol = LauncherImage()
  private let title = NewTabLabel.launcherLabel(lines: 0)
  private let detail = NewTabLabel.launcherLabel(lines: 2)
  private var chooser: LauncherChoice?
  private var launcher: NewTabLauncher?
  private var style: NewTabPageStyle?
  private struct Measurement {
    let width, title, detail: CGFloat
  }
  private var measured: Measurement?
  var open: ((NewTabLauncher) -> Void)?
  var choose: ((NewTabLauncher, String) -> Void)?

  #if os(macOS)
    override var isFlipped: Bool { true }
    private var tracking: NSTrackingArea?
    override func updateTrackingAreas() {
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(
        rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited],
        owner: self)
      addTrackingArea(area)
      tracking = area
      super.updateTrackingAreas()
    }
    override func mouseEntered(with event: NSEvent) {
      if launcher?.enabled == true { layer?.backgroundColor = style?.hover.cgColor }
    }
    override func mouseExited(with event: NSEvent) {
      layer?.backgroundColor = style?.surface.cgColor
    }
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    for view in [symbol, title, detail, primary] as [LoopingPlatformView] { addSubview(view) }
    #if os(macOS)
      wantsLayer = true
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      primary.setAccessibilityElement(true)
      primary.isBordered = false
      primary.title = ""
      primary.target = self
      primary.action = #selector(activate)
      for view in [symbol, title, detail] as [NSView] { view.setAccessibilityElement(false) }
    #else
      primary.isPointerInteractionEnabled = true
      primary.addAction(
        UIAction { [weak self] _ in self?.activate() }, for: .primaryActionTriggered)
      symbol.contentMode = .scaleAspectFit
      for view in [symbol, title, detail] as [UIView] { view.isAccessibilityElement = false }
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  @objc private func activate() {
    if let launcher, launcher.enabled { open?(launcher) }
  }

  func show(_ next: NewTabLauncher, style: NewTabPageStyle) {
    guard launcher != next || self.style != style else { return }
    measured = nil
    launcher = next
    self.style = style
    let identifier = "newtab-\(next.id)"
    let spoken = "\(next.title), \(next.detail)"
    title.showLauncherText(next.title, font: style.label, color: style.primary, rtl: style.rtl)
    detail.showLauncherText(
      next.detail, font: style.caption, color: style.secondary, rtl: style.rtl)
    primary.isEnabled = next.enabled
    #if os(macOS)
      symbol.image = NSImage(systemSymbolName: next.symbol, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: style.title.pointSize, weight: .regular))
      symbol.contentTintColor = style.secondary
      primary.setAccessibilityIdentifier(identifier)
      primary.setAccessibilityLabel(spoken)
      alphaValue = next.enabled ? 1 : 0.5
      let backing = layer
    #else
      symbol.image = UIImage(
        systemName: next.symbol, withConfiguration: UIImage.SymbolConfiguration(font: style.title))
      symbol.tintColor = style.secondary
      primary.accessibilityIdentifier = identifier
      primary.accessibilityLabel = spoken
      alpha = next.enabled ? 1 : 0.5
      let backing: CALayer? = layer
    #endif
    backing?.backgroundColor = style.surface.cgColor
    backing?.borderColor = style.border.cgColor
    backing?.borderWidth = style.borderWidth
    backing?.cornerRadius = Theme.Radius.medium
    updateChooser(for: next)
    #if os(macOS)
      setAccessibilityChildren([primary, chooser].compactMap { $0 })
    #else
      accessibilityElements = [primary, chooser].compactMap { $0 }
    #endif
  }

  func height(width: CGFloat) -> CGFloat {
    let pad = Theme.Spacing.large
    let text = textHeights(width: max(0, width - 2 * pad))
    return 2 * pad + max(92, symbolHeight + text.title + text.detail + 2 * Theme.Spacing.small)
  }

  private func textHeights(width: CGFloat) -> Measurement {
    if let measured, measured.width == width { return measured }
    let result = Measurement(
      width: width, title: title.launcherHeight(width: width),
      detail: detail.launcherHeight(width: width))
    measured = result
    return result
  }

  private var symbolHeight: CGFloat { ceil(style?.title.pointSize ?? 22) + 4 }

  func place() {
    let pad = Theme.Spacing.large
    let width = max(0, bounds.width - 2 * pad)
    let text = textHeights(width: width)
    let rtl = style?.rtl == true
    let side = min(width, symbolHeight)
    symbol.frame = CGRect(
      x: rtl ? bounds.width - pad - side : pad, y: pad, width: side, height: symbolHeight)
    title.frame = CGRect(
      x: pad, y: symbol.frame.maxY + Theme.Spacing.small, width: width,
      height: text.title)
    detail.frame = CGRect(
      x: pad, y: title.frame.maxY + Theme.Spacing.small, width: width,
      height: text.detail)
    primary.frame = bounds
    guard let chooser else { return }
    let inset = Theme.Spacing.medium
    let available = max(0, bounds.width - inset - (pad + side + Theme.Spacing.small))
    let size = chooser.intrinsicContentSize
    let choiceWidth = min(available, max(36, size.width))
    #if os(macOS)
      let choiceHeight = max(22, size.height)
    #else
      let choiceHeight = max(44, size.height)
    #endif
    chooser.frame = CGRect(
      x: rtl ? inset : bounds.width - choiceWidth - inset,
      y: max(0, pad + (symbolHeight - choiceHeight) / 2), width: choiceWidth,
      height: choiceHeight)
  }

  private func updateChooser(for launcher: NewTabLauncher) {
    guard !launcher.choices.isEmpty else {
      chooser?.removeFromSuperview()
      chooser = nil
      return
    }
    let selected: String?
    if case .terminal(_, let name) = launcher { selected = name } else { selected = nil }
    let title = selected ?? String(localized: "Other Profiles")
    let label = selected == nil ? title : String(localized: "Terminal to open")
    let identifier = selected == nil ? "newtab-remote-browser-profiles" : "newtab-terminal-choice"
    #if os(macOS)
      let button = menuButton(names: launcher.choices, title: title, selected: selected)
      button.controlSize = .small
      button.setAccessibilityLabel(label)
      button.setAccessibilityIdentifier(identifier)
    #else
      let button = chooser ?? UIButton(type: .system)
      button.setTitle(title, for: .normal)
      button.titleLabel?.font = style?.caption
      button.titleLabel?.lineBreakMode = .byTruncatingTail
      button.showsMenuAsPrimaryAction = true
      button.menu = UIMenu(
        children: launcher.choices.map { name in
          UIAction(title: name, state: name == selected ? .on : .off) { [weak self] _ in
            self?.choose?(launcher, name)
          }
        })
      button.accessibilityLabel = label
      button.accessibilityIdentifier = identifier
    #endif
    if chooser == nil { addSubview(button) }
    chooser = button
  }

  #if os(macOS)
    private func menuButton(names: [String], title: String, selected: String?) -> NSButton {
      let button: NSButton
      if let selected {
        let popup = chooser as? NSPopUpButton ?? NSPopUpButton(frame: .zero, pullsDown: false)
        popup.removeAllItems()
        popup.addItems(withTitles: names)
        popup.selectItem(withTitle: selected)
        popup.toolTip = String(localized: "Choose the terminal that opens")
        for item in popup.itemArray {
          item.target = self
          item.action = #selector(chooseItem(_:))
        }
        button = popup
      } else {
        button =
          chooser ?? NSButton(title: title, target: self, action: #selector(openProfiles(_:)))
        let menu = NSMenu()
        for name in names {
          menu.addItem(withTitle: name, action: #selector(chooseItem(_:)), keyEquivalent: "")
            .target = self
        }
        button.menu = menu
        button.toolTip = title
      }
      return button
    }

    @objc private func openProfiles(_ sender: NSButton) {
      sender.menu?.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY), in: sender)
    }

    @objc private func chooseItem(_ item: NSMenuItem) {
      if let launcher { choose?(launcher, item.title) }
    }
  #endif
}
