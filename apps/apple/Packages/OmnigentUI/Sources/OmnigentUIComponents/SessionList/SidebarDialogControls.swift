import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The same option is a checkbox on Mac and a labeled switch on touch screens.
final class SidebarOption: NativeSlot {
  private let observation = NativeObservation()

  init(
    _ title: String, value: NativeValue<Bool>, id: String, label: String? = nil,
    font: NativeFont? = nil, in context: NativeViewContext
  ) {
    super.init(frame: .zero)
    #if os(macOS)
      let button = ContentAction(title, in: context) { value.value.toggle() }
      button.setButtonType(.switch)
      button.font = font ?? context.font(.body)
      button.setAccessibilityLabel(label ?? title)
      button.identify(id)
      content = button
      observation.bind {
        value.value
      } update: { [weak button] in
        button?.state = $0 ? .on : .off
      }
    #else
      let toggle = UISwitch()
      toggle.accessibilityLabel = label ?? title
      toggle.isEnabled = context.isEnabled
      toggle.identify(id)
      toggle.addAction(
        UIAction { [weak toggle] _ in
          if let toggle { value.value = toggle.isOn }
        }, for: .valueChanged)
      let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
      let caption = contentLabel(title, font: font ?? context.font(.body))
      caption.isAccessibilityElement = false
      row.append(caption, share: 1)
      row.append(toggle)
      content = row
      observation.bind {
        value.value
      } update: { [weak toggle] in
        toggle?.isOn = $0
      }
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
}

enum SidebarDialog {
  enum Role { case cancel, accept, destructive }

  static func button(
    _ title: String, role: Role, id: String? = nil,
    in context: NativeViewContext, action: @escaping @MainActor () -> Void
  ) -> ContentAction {
    let button = ContentAction(title, in: context, action: action)
    button.identify(id)
    #if os(macOS)
      button.isBordered = true
      button.bezelStyle = .push
      button.hasDestructiveAction = role == .destructive
      button.keyEquivalent = role == .cancel ? "\u{1b}" : "\r"
    #else
      if role == .destructive { button.tintColor = .systemRed }
    #endif
    return button
  }

  static func footer(_ actions: [ContentAction]) -> NativeStack {
    let footer = NativeStack(.horizontal, spacing: Theme.Spacing.medium)
    footer.appendSpace()
    for action in actions { footer.append(action) }
    return footer
  }
}
