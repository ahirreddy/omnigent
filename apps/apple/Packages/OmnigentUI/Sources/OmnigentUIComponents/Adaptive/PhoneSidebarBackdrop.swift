#if os(iOS)
  import SwiftUI
  import UIKit

  /// The tap target covering a chat while its temporary sidebar is open.
  struct PhoneSidebarBackdrop: UIViewRepresentable {
    let layout: PhoneSidebarLayout
    let shown: Bool
    let close: () -> Void

    func makeUIView(context: Context) -> Button { Button(frame: .zero) }

    func updateUIView(_ button: Button, context: Context) {
      button.close = close
      button.semanticContentAttribute =
        context.environment.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      button.accessibilityLabel = String(
        localized: "Close sidebar", locale: context.environment.locale)
      button.edge.isHidden = layout != .folded
      button.backgroundColor = UIColor.black.withAlphaComponent(layout == .drawer ? 0.24 : 0.06)
      button.isEnabled = shown
      button.isAccessibilityElement = shown
      let alpha: CGFloat = shown ? 1 : 0
      if button.alpha != alpha { context.animate { button.alpha = alpha } }
    }

    final class Button: TouchPrimaryActionButton {
      fileprivate let edge = UIView()
      fileprivate var close: (() -> Void)?

      override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "phone-sidebar-dismiss"
        alpha = 0
        addTarget(self, action: #selector(dismiss), for: .primaryActionTriggered)
        edge.backgroundColor = UIColor.black.withAlphaComponent(0.12)
        edge.isUserInteractionEnabled = false
        edge.isAccessibilityElement = false
        edge.layer.shadowColor = UIColor.black.cgColor
        edge.layer.shadowOpacity = 0.25
        edge.layer.shadowOffset = .zero
        edge.layer.shadowRadius = 3
        addSubview(edge)
        edge.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
          edge.leadingAnchor.constraint(equalTo: leadingAnchor),
          edge.topAnchor.constraint(equalTo: topAnchor),
          edge.bottomAnchor.constraint(equalTo: bottomAnchor),
          edge.widthAnchor.constraint(equalToConstant: 1),
        ])
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { nil }

      override func layoutSubviews() {
        super.layoutSubviews()
        if edge.layer.shadowPath?.boundingBox != edge.bounds {
          edge.layer.shadowPath = CGPath(rect: edge.bounds, transform: nil)
        }
      }

      @objc private func dismiss() { close?() }
    }
  }
#endif
