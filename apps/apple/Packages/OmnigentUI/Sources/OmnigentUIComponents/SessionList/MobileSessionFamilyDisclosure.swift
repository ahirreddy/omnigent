#if os(iOS)
  import SwiftUI
  import UIKit

  struct MobileSessionFamilyDisclosure: UIViewRepresentable {
    let sessionID: String
    let isExpanded: Bool
    let toggle: @MainActor () -> Void

    final class Coordinator {
      var toggle: (@MainActor () -> Void)?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> TouchPrimaryActionButton {
      let button = TouchPrimaryActionButton(type: .system)
      let coordinator = context.coordinator
      button.addAction(UIAction { _ in coordinator.toggle?() }, for: .primaryActionTriggered)
      button.contentHorizontalAlignment = .leading
      button.isPointerInteractionEnabled = true
      return button
    }

    func updateUIView(_ button: TouchPrimaryActionButton, context: Context) {
      context.coordinator.toggle = toggle
      button.accessibilityIdentifier = "session-family-toggle-\(sessionID)"
      button.accessibilityValue = isExpanded ? "Expanded" : "Collapsed"
      button.accessibilityLabel = isExpanded ? "Collapse session family" : "Expand session family"
      button.toolTip = button.accessibilityLabel
      button.tintColor = UIColor(Theme.mutedText.resolve(in: context.environment))
      button.semanticContentAttribute =
        context.environment.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      let symbol = isExpanded ? "chevron.down" : "chevron.forward"
      let configuration = UIImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
      button.setImage(UIImage(systemName: symbol, withConfiguration: configuration), for: .normal)
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize, uiView: TouchPrimaryActionButton, context: Context
    ) -> CGSize? {
      let height = proposal.height.flatMap { $0.isFinite ? $0 : nil } ?? SessionFamilyMetrics.gutter
      return CGSize(
        width: SessionFamilyMetrics.gutter, height: max(SessionFamilyMetrics.gutter, height))
    }
  }
#endif
