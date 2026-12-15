import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct ApproveButton {
  enum Size { case small, regular, large }
  let title: String
  let cardID: String
  let isEnabled: Bool
  let ownsShortcut: Bool
  let identifier: String
  var controlSize: Size = .large
  let isProminent: Bool
  let action: @MainActor () -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    #if os(macOS)
      return MacDecisionActionButton(
        title: title, enabled: isEnabled, shortcut: ownsShortcut, identifier: identifier,
        large: controlSize == .large, prominent: isProminent, action: action
      ).makeView(in: context)
    #else
      let button = ContentAction(title, in: context, action: action)
      var configuration: UIButton.Configuration = isProminent ? .filled() : .bordered()
      configuration.title = title
      configuration.buttonSize =
        controlSize == .large ? .large : (controlSize == .regular ? .medium : .small)
      configuration.baseBackgroundColor = isProminent ? Theme.accent.resolve(in: context) : nil
      button.configuration = configuration
      button.isEnabled = isEnabled && context.isEnabled
      button.explain(ownsShortcut ? "\(title) (Command-Return)" : title)
      return button.named(identifier)
    #endif
  }
}

struct DecisionFooter {
  let card: DecisionCard
  let phase: DecisionPhase
  let isReadOnly: Bool

  func makeView(in context: NativeViewContext) -> NativeView {
    let prefix = context.decisionIDPrefix
    switch phase {
    case .pending:
      guard isReadOnly else { return NativeSlot(frame: .zero) }
      return contentCaption(
        "Read-only access cannot respond to this request.", symbol: "eye", in: context
      ).named("\(prefix)decision-read-only-\(card.id)")
    case .resolving: return LoadingCaptionView(title: "Sending your response")
    case .answered(let summary, _):
      return contentCaption(
        "\(summary). Waiting for the server to confirm.", symbol: "checkmark.circle.fill",
        in: context
      ).named("\(prefix)decision-status-\(card.id)")
    case .failed(let message):
      return contentCaption(
        message, symbol: "exclamationmark.triangle.fill", in: context,
        color: Theme.failure.resolve(in: context), selectable: true
      ).named("\(prefix)decision-error-\(card.id)")
    }
  }
}

struct DecisionStateGlyph {
  let card: DecisionCard
  let phase: DecisionPhase

  func makeView(in context: NativeViewContext) -> NativeView {
    contentIcon(symbol, size: 18, color: tint.resolve(in: context))
  }

  var symbol: String {
    switch phase {
    case .answered: return "checkmark.circle.fill"
    case .failed: return "exclamationmark.triangle.fill"
    case .pending, .resolving: break
    }
    if card.permissions.plan != nil { return "list.bullet.clipboard" }
    if card.permissions.command != nil { return "terminal" }
    if !card.permissions.files.isEmpty { return "pencil" }
    switch card.kind {
    case .approval: return "hand.raised.fill"
    case .choice, .form: return "questionmark.bubble.fill"
    case .externalPage, .unsupported: return "safari"
    }
  }

  var tint: ThemeColor {
    switch phase {
    case .answered: Theme.success
    case .failed: Theme.failure
    case .pending, .resolving: .approval
    }
  }
}

/// Align overflow actions to the trailing edge when the buttons fit on a single line.
final class ApprovalActionLayout: FlowLayout {
  var hasMenu = false

  override func arrange(in rect: CGRect) {
    let buttons = subviews.filter { !$0.isHidden }
    let sizes = buttons.map { $0.contentSizeThatFits() }
    let ideal = sizes.reduce(0) { $0 + $1.width } + CGFloat(max(0, sizes.count - 1)) * spacing
    guard ideal <= rect.width else {
      super.arrange(in: rect)
      return
    }
    var leading: CGFloat = 0
    for (index, button) in buttons.enumerated() {
      let size = sizes[index]
      if hasMenu && index == buttons.count - 1 { leading = rect.width - size.width }
      let originX = isLayoutRightToLeft ? rect.maxX - leading - size.width : rect.minX + leading
      button.place(
        in: CGRect(
          x: originX, y: rect.midY - size.height / 2, width: size.width, height: size.height))
      leading += size.width + spacing
    }
  }
}
