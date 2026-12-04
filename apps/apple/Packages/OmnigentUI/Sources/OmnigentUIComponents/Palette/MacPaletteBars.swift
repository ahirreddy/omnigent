#if os(macOS)
  import AppKit

  final class MacPaletteBars: NSObject {
    let header = NSStackView()
    let context = NSStackView()
    let footer = NSStackView()
    private let scope = NSSegmentedControl(
      labels: PaletteScope.allCases.map(\.rawValue), trackingMode: .selectOne, target: nil,
      action: nil)
    private let location = NSTextField(labelWithString: "")
    private let unavailable = NSTextField(wrappingLabelWithString: "")
    private let help = NSTextField(wrappingLabelWithString: "")
    private let shortcut = NSTextField(labelWithString: "")
    private let back = NSButton()
    private let close = NSButton()
    private let actions = NSButton()
    private var surface: PaletteSurface?

    override init() {
      super.init()
      icon(back, symbol: "chevron.backward", id: "palette-back", action: #selector(goBack))
      icon(close, symbol: "xmark", id: "palette-close", action: #selector(dismiss))
      actions.isBordered = false
      actions.target = self
      actions.action = #selector(openActions)
      actions.setAccessibilityIdentifier("palette-show-actions")
      actions.keyEquivalent = "\r"
      actions.keyEquivalentModifierMask = .command
      scope.target = self
      scope.action = #selector(selectScope)
      scope.setAccessibilityIdentifier("palette-scope")
      for label in [location, unavailable, help, shortcut] {
        label.font = .preferredFont(forTextStyle: .caption1)
      }
      for label in [location, help, shortcut] { label.textColor = .secondaryLabelColor }
      location.lineBreakMode = .byTruncatingTail
      location.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      actions.font = help.font
      for stack in [header, context, footer] {
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = Theme.Spacing.small
      }
      for child in [scope, unavailable, spacer(), location] { context.addArrangedSubview(child) }
      for child in [help, spacer(), actions, shortcut] { footer.addArrangedSubview(child) }
    }

    func installSearch(_ search: NSSearchField) {
      for child in [back, search, close] { header.addArrangedSubview(child) }
    }

    private func spacer() -> NSView {
      let space = NSView()
      space.setAccessibilityElement(false)
      space.setContentHuggingPriority(.fittingSizeCompression, for: .horizontal)
      return space
    }

    private func icon(_ button: NSButton, symbol: String, id: String, action: Selector) {
      button.title = ""
      button.isBordered = false
      button.imagePosition = .imageOnly
      button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      button.target = self
      button.action = action
      button.setAccessibilityIdentifier(id)
    }

    func update(_ next: PaletteSurface, enabled: Bool) {
      let previous = surface
      surface = next
      if previous?.locale != next.locale {
        back.setAccessibilityLabel(String(localized: "Back", locale: next.locale))
        close.setAccessibilityLabel(String(localized: "Close", locale: next.locale))
        scope.setAccessibilityLabel(String(localized: "Search scope", locale: next.locale))
        actions.title = next.actionsTitle
        shortcut.stringValue = next.shortcut
      }
      if previous == nil || (previous?.back == nil) != (next.back == nil)
        || previous?.locale != next.locale
      {
        back.isHidden = next.back == nil
        help.stringValue = next.keyHelp
      }
      if previous == nil || previous?.scope != next.scope {
        scope.isHidden = next.scope == nil
        scope.selectedSegment = PaletteScope.allCases.firstIndex { $0 == next.scope } ?? -1
      }
      if previous == nil || previous?.unavailableAction != next.unavailableAction {
        unavailable.isHidden = next.unavailableAction == nil
        unavailable.stringValue = next.unavailableAction ?? ""
      }
      if previous?.contextTitle != next.contextTitle { location.stringValue = next.contextTitle }
      if previous == nil || (previous?.showActions == nil) != (next.showActions == nil) {
        actions.isHidden = next.showActions == nil
        shortcut.isHidden = next.showActions != nil
      }
      for control: NSControl in [back, close, actions, scope] where control.isEnabled != enabled {
        control.isEnabled = enabled
      }
    }

    @objc private func goBack() { surface?.back?() }
    @objc private func dismiss() { surface?.dismiss() }
    @objc private func openActions() { surface?.showActions?() }

    @objc private func selectScope() {
      let index = scope.selectedSegment
      guard PaletteScope.allCases.indices.contains(index) else { return }
      surface?.changeScope(PaletteScope.allCases[index])
    }
  }
#endif
