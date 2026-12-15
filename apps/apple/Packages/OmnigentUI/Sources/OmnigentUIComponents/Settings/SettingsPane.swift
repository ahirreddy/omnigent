import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The server can publish new values while a field is being edited or a sheet is open.
protocol SettingsPane: SettingsContent {
  static func controls(_ input: NativeValue<Self>, in context: NativeViewContext) -> NativeView
  func refresh(_ view: NativeView) -> Bool
}

extension SettingsPane {
  func makeView(in context: NativeViewContext) -> NativeView {
    ContentFormHost(self) { Self.controls($0, in: context) }
  }

  func refresh(_ view: NativeView) -> Bool {
    guard let form = view as? ContentFormHost<Self> else { return false }
    form.input.value = self
    return true
  }
}

/// The same validity check serves the default button and Return in a text field.
final class SettingsSubmit: NativeSlot {
  let button: ContentAction
  private let enabled = NativeObservation()
  private let isValid: @MainActor () -> Bool
  private let action: () -> Void

  init(
    _ title: String, identifier: String? = nil, primary: Bool = false,
    in context: NativeViewContext, enabled: @escaping @MainActor () -> Bool,
    action: @escaping () -> Void
  ) {
    self.isValid = { context.isEnabled && enabled() }
    self.action = action
    button = ContentAction(title, in: context) {}
    super.init(frame: .zero)
    button.invoke = { [weak self] in self?.submit() }
    button.identify(identifier)
    if primary {
      #if os(macOS)
        button.isBordered = true
        button.bezelStyle = .rounded
        button.keyEquivalent = "\r"
      #else
        button.configuration?.baseForegroundColor = .white
        button.configuration?.background.backgroundColor = context.controlAccent
      #endif
    }
    content = button
    self.enabled.bind(isValid) { [weak button] in button?.isEnabled = $0 }
  }

  func submit() {
    if isValid() { action() }
  }
}

extension NativeViewContext {
  func settingsError(_ text: String) -> NativeView {
    contentCaption(
      text, symbol: "exclamationmark.triangle.fill", in: self,
      color: .systemRed, selectable: true)
  }

  func settingsActions(_ buttons: [NativeView], leading: NativeView? = nil) -> NativeView {
    let bar = NativeStack(.horizontal, spacing: 10, alignment: .center)
    bar.append(leading ?? NativeSlot(frame: .zero), share: 1)
    for button in buttons { bar.append(button) }
    return bar
  }

  func settingsCancel() -> ContentAction {
    let cancel = ContentAction("Cancel", in: self) { dismiss() }
    #if os(macOS)
      cancel.keyEquivalent = "\u{1B}"
    #endif
    return cancel
  }

  func settingsProgress(_ active: NativeValue<Bool>) -> NativeView {
    ObservedContent(
      reading: { active.value },
      render: { working in
        guard working else { return nil }
        #if os(macOS)
          let spinner = NSProgressIndicator()
          spinner.style = .spinning
          spinner.controlSize = .small
          spinner.startAnimation(nil)
        #else
          let spinner = UIActivityIndicatorView(style: .medium)
          spinner.startAnimating()
        #endif
        return spinner
      })
  }
}

extension NativeViewContext {
  func settingsField(
    _ title: String, placeholder: String? = nil,
    text: NativeValue<String>, secure: Bool = false, identifier: String? = nil
  ) -> NativeView {
    let field = ContentField(placeholder ?? title, text: text, secure: secure, in: self)
    field.field.describeContent(title)
    field.field.identify(identifier)
    field.setEditable(isEnabled)
    let line = NativeStack(.horizontal, spacing: 8, alignment: .center)
    line.append(settingsCaption(title), share: 1)
    line.append(field, share: 2)
    return line
  }

  func settingsMenu(_ title: String, entries: @escaping @MainActor () -> [TabMenuEntry])
    -> NativeView
  {
    #if os(macOS)
      let button = MacDeferredMenuButton(frame: .zero, pullsDown: true)
      button.addItem(withTitle: title)
      button.entries = entries
      button.isEnabled = isEnabled
      return button
    #else
      return contentMenu(title, symbol: "chevron.down", iconOnly: false, in: self, entries: entries)
    #endif
  }
}
