import OmnigentPlatform

enum QueuedMessageAction: Hashable {
  case edit, sendNow, retry, remove, save, cancel

  var symbol: String? {
    switch self {
    case .edit: "pencil"
    case .sendNow, .retry: "arrow.up"
    case .remove: "xmark"
    case .save, .cancel: nil
    }
  }

  func title(in locale: Locale) -> String {
    switch self {
    case .edit: String(localized: "Edit", locale: locale)
    case .sendNow: String(localized: "Send now", locale: locale)
    case .retry: String(localized: "Retry", locale: locale)
    case .remove: String(localized: "Remove", locale: locale)
    case .save: String(localized: "Save", locale: locale)
    case .cancel: String(localized: "Cancel", locale: locale)
    }
  }

  func help(running: Bool, locale: Locale) -> String {
    switch self {
    case .edit: String(localized: "Edit this queued message", locale: locale)
    case .sendNow where running:
      String(localized: "Send now and steer the running turn", locale: locale)
    case .sendNow, .save, .cancel: title(in: locale)
    case .retry: String(localized: "Send this message again", locale: locale)
    case .remove: String(localized: "Remove from the queue", locale: locale)
    }
  }

  func identifier(for id: String) -> String {
    switch self {
    case .edit: "queued-edit-\(id)"
    case .sendNow, .retry: "queued-send-now-\(id)"
    case .remove: "queued-remove-\(id)"
    case .save: "queued-edit-save-\(id)"
    case .cancel: "queued-edit-cancel-\(id)"
    }
  }
}

struct QueuedMessageButton {
  let kind: QueuedMessageAction
  let messageID: String
  let running: Bool
  let press: () -> Void

  final class Coordinator: NSObject {
    var press: (() -> Void)?
    var kind: QueuedMessageAction?
    var fontSize: CGFloat?
    @objc func activate() { press?() }
  }

  func makeCoordinator() -> Coordinator { Coordinator() }
}

#if os(macOS)
  import AppKit

  extension QueuedMessageButton: NativeControlConfiguration {
    typealias Control = MacDecisionButton
    func makeControl(context: Context) -> MacDecisionButton {
      let button = MacDecisionButton(frame: .zero)
      button.secondary = true
      button.controlSize = .small
      button.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
      button.imageScaling = .scaleProportionallyDown
      button.contentTintColor = .secondaryLabelColor
      return button
    }

    func refresh(_ button: MacDecisionButton, context: Context) {
      let locale = context.environment.locale
      let title = kind.title(in: locale)
      let help = kind.help(running: running, locale: locale)
      button.onPress = { _ in press() }
      button.identify(kind.identifier(for: messageID), title: title)
      if context.coordinator.kind != kind {
        context.coordinator.kind = kind
        button.imagePosition = kind.symbol == nil ? .noImage : .imageLeading
        button.image = kind.symbol.flatMap { symbol in
          NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: NSFont.smallSystemFontSize, weight: .regular))
        }
      }
      if button.isEnabled != context.environment.isEnabled {
        button.isEnabled = context.environment.isEnabled
      }
      if button.toolTip != help {
        button.toolTip = help
        button.setAccessibilityHelp(help)
      }
      if button.accessibilityLabel() != title { button.setAccessibilityLabel(title) }
    }

    func measure(_ proposal: ControlSizeLimit, control nsView: MacDecisionButton, context: Context)
      -> CGSize?
    {
      let size = nsView.intrinsicContentSize
      return CGSize(
        width: min(size.width + 4, proposal.width ?? .infinity), height: max(22, size.height))
    }
  }
#else
  import UIKit

  extension QueuedMessageButton: NativeControlConfiguration {
    typealias Control = UIButton
    func makeControl(context: Context) -> UIButton {
      let button = UIButton(type: .system)
      button.tintColor = .secondaryLabel
      button.addTarget(
        context.coordinator, action: #selector(Coordinator.activate), for: .primaryActionTriggered)
      return button
    }

    func refresh(_ button: UIButton, context: Context) {
      let locale = context.environment.locale
      let title = kind.title(in: locale)
      let coordinator = context.coordinator
      coordinator.press = press
      let traits = UITraitCollection(
        preferredContentSizeCategory: context.environment.dynamicTypeSize.category)
      let size = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traits).pointSize
      if coordinator.kind != kind || coordinator.fontSize != size
        || button.configuration?.title != title
      {
        var config = UIButton.Configuration.plain()
        config.title = title
        config.image = kind.symbol.flatMap { UIImage(systemName: $0) }
        config.imagePadding = Theme.Spacing.extraSmall
        config.contentInsets = .zero
        config.preferredSymbolConfigurationForImage = .init(pointSize: size, weight: .regular)
        config.titleTextAttributesTransformer = .init { incoming in
          var attributes = incoming
          attributes.font = .systemFont(ofSize: size)
          return attributes
        }
        button.configuration = config
        coordinator.kind = kind
        coordinator.fontSize = size
      }
      button.accessibilityLabel = title
      button.accessibilityIdentifier = kind.identifier(for: messageID)
      let hint = kind.help(running: running, locale: locale)
      button.accessibilityHint = hint
      button.toolTip = hint
      if button.isEnabled != context.environment.isEnabled {
        button.isEnabled = context.environment.isEnabled
      }
    }

    func measure(_ proposal: ControlSizeLimit, control uiView: UIButton, context: Context)
      -> CGSize?
    {
      let size = uiView.intrinsicContentSize
      return CGSize(
        width: min(size.width + 4, proposal.width ?? .infinity), height: max(44, size.height))
    }
  }
#endif
