#if os(iOS)
  import SwiftUI
  import UIKit

  struct MobileConnectingCard: UIViewRepresentable {
    let title: String
    let host: String
    let cancel: @MainActor () -> Void

    func makeUIView(context: Context) -> Card { Card(frame: .zero) }

    func updateUIView(_ card: Card, context: Context) {
      card.update(self, environment: context.environment)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Card, context: Context) -> CGSize? {
      let width = max(0, min(proposal.width ?? AuthMetrics.cardWidth, AuthMetrics.cardWidth))
      let target = CGSize(width: width, height: UIView.layoutFittingCompressedSize.height)
      return uiView.systemLayoutSizeFitting(
        target, withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel
      )
    }

    final class Card: UIStackView {
      private let progress = UIActivityIndicatorView(style: .large)
      private let heading = UILabel()
      private let hostname = UILabel()
      private let cancelButton = UIButton(type: .system)
      private let spacer = UIView()
      private var cancel: (@MainActor () -> Void)?

      override init(frame: CGRect) {
        super.init(frame: frame)
        axis = .vertical
        spacing = 10
        accessibilityIdentifier = "auth.connecting"
        let indicatorRow = UIStackView(arrangedSubviews: [progress, UIView()])
        progress.hidesWhenStopped = false
        progress.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        progress.isAccessibilityElement = true
        addArrangedSubview(indicatorRow)
        heading.numberOfLines = 0
        heading.accessibilityTraits.insert(.header)
        hostname.numberOfLines = 0
        hostname.textColor = .secondaryLabel
        addArrangedSubview(heading)
        addArrangedSubview(hostname)
        setCustomSpacing(AuthMetrics.sectionSpacing, after: hostname)
        var buttonStyle = UIButton.Configuration.gray()
        buttonStyle.buttonSize = .large
        cancelButton.configuration = buttonStyle
        cancelButton.accessibilityIdentifier = "auth.cancel"
        cancelButton.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        cancelButton.addTarget(
          self, action: #selector(cancelConnection), for: .primaryActionTriggered)
        addArrangedSubview(UIStackView(arrangedSubviews: [spacer, cancelButton]))
      }

      @available(*, unavailable)
      required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

      override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { progress.stopAnimating() } else { progress.startAnimating() }
      }

      func update(_ card: MobileConnectingCard, environment: EnvironmentValues) {
        cancel = card.cancel
        if heading.text != card.title {
          heading.text = card.title
          progress.accessibilityLabel = card.title
        }
        if hostname.text != card.host { hostname.text = card.host }
        let titleFont =
          Font.title2.weight(.semibold)
          .resolve(in: environment.fontResolutionContext).ctFont as UIFont
        let hostFont = Font.callout.resolve(in: environment.fontResolutionContext).ctFont as UIFont
        if heading.font != titleFont { heading.font = titleFont }
        if hostname.font != hostFont { hostname.font = hostFont }
        semanticContentAttribute =
          environment.layoutDirection == .rightToLeft
          ? .forceRightToLeft : .forceLeftToRight
        heading.textAlignment = environment.layoutDirection == .rightToLeft ? .right : .left
        hostname.textAlignment = heading.textAlignment
        let compact = environment.horizontalSizeClass == .compact
        if spacer.isHidden != compact { spacer.isHidden = compact }
        cancelButton.isEnabled = environment.isEnabled
        let label = String(localized: "Cancel", locale: environment.locale)
        if cancelButton.configuration?.title != label { cancelButton.configuration?.title = label }
      }

      @objc private func cancelConnection() {
        guard cancelButton.isEnabled else { return }
        cancel?()
      }
    }
  }
#endif
