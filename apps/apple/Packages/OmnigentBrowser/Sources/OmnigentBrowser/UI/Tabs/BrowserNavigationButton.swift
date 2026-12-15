import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A navigation control keeps its keyboard focus and accessibility identity through a page load.
final class BrowserNavigationButton: NativeLayoutView {
  enum Action: String {
    case back, forward, reload, stop

    var label: String {
      switch self {
      case .back: String(localized: "Back")
      case .forward: String(localized: "Forward")
      case .reload: String(localized: "Reload")
      case .stop: String(localized: "Stop")
      }
    }

    var symbol: String {
      switch self {
      case .back: "chevron.backward"
      case .forward: "chevron.forward"
      case .reload: "arrow.clockwise"
      case .stop: "xmark"
      }
    }

    func isEnabled(in model: BrowserTabModel) -> Bool {
      switch self {
      case .back: model.canGoBack
      case .forward: model.canGoForward
      case .reload: model.tab != nil
      case .stop: true
      }
    }
  }

  private let button = BrowserButton("", style: .plain)
  private let observation = NativeObservation()
  private struct State: Equatable {
    let displayed: Action
    let enabled: Bool
  }

  init(model: BrowserTabModel, action: Action) {
    super.init(frame: .zero)
    addSubview(button)
    #if os(iOS)
      button.tintColor = .label
      button.isPointerInteractionEnabled = true
    #endif
    observation.bind {
      let displayed: Action = action == .reload && model.isLoading ? .stop : action
      return State(displayed: displayed, enabled: displayed.isEnabled(in: model))
    } update: { [weak self] state in
      self?.apply(state, model: model)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func apply(_ state: State, model: BrowserTabModel) {
    let action = state.displayed
    button.setLabel(action.label, icon: action.symbol)
    button.browserID("browser.\(action.rawValue)")
    button.isEnabled = state.enabled
    #if os(macOS)
      button.toolTip =
        action == .reload
        ? String(localized: "Reload (⇧⌘R reloads without the cache)") : action.label
    #else
      button.configuration?.baseForegroundColor = .label
      button.configuration?.preferredSymbolConfigurationForImage =
        .init(textStyle: action == .back || action == .forward ? .title3 : .body)
    #endif
    button.pressed = {
      guard action.isEnabled(in: model) else { return }
      switch action {
      case .back: model.goBack()
      case .forward: model.goForward()
      case .reload: model.reload()
      case .stop: model.stopLoading()
      }
    }
  }
}
