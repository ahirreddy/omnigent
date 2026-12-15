#if os(iOS)
  import UIKit

  struct MobileConnectingCard {
    let title: String
    let host: String
    let cancel: @MainActor () -> Void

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

      func update(_ card: MobileConnectingCard, environment: AuthLayout) {
        cancel = card.cancel
        if heading.text != card.title {
          heading.text = card.title
          progress.accessibilityLabel = card.title
        }
        if hostname.text != card.host { hostname.text = card.host }
        let size = UIFont.preferredFont(forTextStyle: .title2, compatibleWith: traitCollection)
        let titleFont = UIFont.systemFont(ofSize: size.pointSize, weight: .semibold)
        let hostFont = UIFont.preferredFont(forTextStyle: .callout, compatibleWith: traitCollection)
        if heading.font != titleFont { heading.font = titleFont }
        if hostname.font != hostFont { hostname.font = hostFont }
        semanticContentAttribute =
          environment.rtl
          ? .forceRightToLeft : .forceLeftToRight
        heading.textAlignment = environment.rtl ? .right : .left
        hostname.textAlignment = heading.textAlignment
        let compact = environment.compact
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
