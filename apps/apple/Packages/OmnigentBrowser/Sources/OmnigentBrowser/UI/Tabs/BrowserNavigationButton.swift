import SwiftUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A navigation control keeps its keyboard focus and accessibility identity through a page load.
struct BrowserNavigationButton: View {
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

  let model: BrowserTabModel
  let action: Action

  var body: some View {
    let displayed: Action = action == .reload && model.isLoading ? .stop : action
    NavigationControl(model: model, action: displayed)
      .disabled(!displayed.isEnabled(in: model))
  }
}

private struct NavigationControl {
  typealias Action = BrowserNavigationButton.Action
  let model: BrowserTabModel
  let action: Action

  func makeCoordinator() -> Coordinator { Coordinator() }

  final class Coordinator: NSObject {
    weak var model: BrowserTabModel?
    var displayed: Action?

    @objc func activate() {
      guard let model, let displayed, displayed.isEnabled(in: model) else { return }
      switch displayed {
      case .back: model.goBack()
      case .forward: model.goForward()
      case .reload: model.reload()
      case .stop: model.stopLoading()
      }
    }
  }
}

#if os(macOS)
  extension NavigationControl: NSViewRepresentable {
    func makeNSView(context: Context) -> NSButton {
      let button = NSButton()
      button.isBordered = false
      button.imagePosition = .imageOnly
      button.title = ""
      button.target = context.coordinator
      button.action = #selector(Coordinator.activate)
      return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
      context.coordinator.model = model
      if button.isEnabled != context.environment.isEnabled {
        button.isEnabled = context.environment.isEnabled
      }
      guard context.coordinator.displayed != action else { return }
      context.coordinator.displayed = action
      button.image = NSImage(systemSymbolName: action.symbol, accessibilityDescription: nil)
      button.setAccessibilityLabel(action.label)
      button.setAccessibilityIdentifier("browser.\(action.rawValue)")
      button.toolTip =
        action == .reload
        ? String(localized: "Reload (⇧⌘R reloads without the cache)") : action.label
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSButton, context: Context) -> CGSize? {
      // Reserve the same space for Reload and Stop so the address stays still.
      CGSize(width: action == .back || action == .forward ? 10 : 14, height: 16)
    }
  }
#else
  extension NavigationControl: UIViewRepresentable {
    func makeUIView(context: Context) -> UIButton {
      let button = UIButton(type: .system)
      button.tintColor = .label
      button.isPointerInteractionEnabled = true
      button.addTarget(
        context.coordinator, action: #selector(Coordinator.activate), for: .primaryActionTriggered)
      return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
      context.coordinator.model = model
      if button.isEnabled != context.environment.isEnabled {
        button.isEnabled = context.environment.isEnabled
      }
      guard context.coordinator.displayed != action else { return }
      context.coordinator.displayed = action
      button.setImage(UIImage(systemName: action.symbol), for: .normal)
      button.setPreferredSymbolConfiguration(
        UIImage.SymbolConfiguration(
          textStyle: action == .back || action == .forward ? .title3 : .body), forImageIn: .normal)
      button.accessibilityLabel = action.label
      button.accessibilityIdentifier = "browser.\(action.rawValue)"
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIButton, context: Context) -> CGSize? {
      let size = uiView.intrinsicContentSize
      return CGSize(
        width: min(proposal.width ?? .infinity, max(44, size.width)),
        height: min(proposal.height ?? .infinity, max(44, size.height)))
    }
  }
#endif
