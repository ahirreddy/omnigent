#if os(iOS)
  import UIKit

  final class MobileAuthBanner: UIView {
    private let icon = UIImageView()
    private let title = UILabel.authText()
    private let message = UILabel.authText()
    private let source = UILabel.authText()
    private let reason = UITextView()
    private let retryButton = AuthPress(frame: .zero)
    private var rtl = false
    private var border = UIColor.separator

    override init(frame: CGRect) {
      super.init(frame: frame)
      layer.cornerRadius = AuthMetrics.radius
      layer.borderWidth = 0.5
      icon.contentMode = .scaleAspectFit
      icon.isAccessibilityElement = false
      reason.backgroundColor = .systemBackground
      reason.layer.cornerRadius = 6
      reason.isEditable = false
      reason.isSelectable = true
      reason.isScrollEnabled = false
      reason.accessibilityIdentifier = "auth.server-reason"
      for control in [icon, title, message, source, reason, retryButton] { addSubview(control) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(
      _ banner: AuthBanner, title override: String?, retry: (@MainActor () -> Void)?, host: AuthView
    ) {
      rtl = host.context.rtl
      message.isHidden = true
      source.isHidden = true
      reason.isHidden = true
      retryButton.isHidden = true
      switch banner {
      case .notice(let value):
        accessibilityIdentifier = "auth.notice"
        backgroundColor = .secondarySystemBackground
        border = .separator
        title.authConfigure(ServerText.escaped(value), font: host.authFont(.callout), rtl: rtl)
        icon.image = UIImage(systemName: "info.circle.fill")
        icon.tintColor = .secondaryLabel
      case .error(let error):
        accessibilityIdentifier = "auth.error"
        backgroundColor = UIColor.systemRed.withAlphaComponent(0.08)
        border = UIColor.systemRed.withAlphaComponent(0.25)
        icon.image = UIImage(systemName: error.symbol)
        icon.tintColor = .systemRed
        title.authConfigure(
          override ?? error.title, font: host.authFont(.callout, weight: .semibold), rtl: rtl)
        if let detail = error.detail {
          message.isHidden = false
          message.authConfigure(
            ServerText.escaped(detail), font: host.authFont(.callout), secondary: true, rtl: rtl)
        }
        if let text = error.refusalReason {
          reason.isHidden = false
          source.isHidden = false
          source.authConfigure(
            "The server said:", font: host.authFont(.caption1), secondary: true, rtl: rtl)
          let escaped = ServerText.escaped(text)
          if reason.text != escaped { reason.text = escaped }
          reason.font = .monospacedSystemFont(
            ofSize: host.authFont(.callout).pointSize, weight: .regular)
          reason.accessibilityLabel = "The server said: \(escaped)"
        }
        if let retry, error.isRetryable {
          retryButton.isHidden = false
          retryButton.configure(
            AuthButton(
              title: "Retry", icon: "arrow.clockwise",
              identifier: "auth.retry", action: retry), context: host.context)
        }
      }
      setNeedsLayout()
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      layer.borderColor = border.resolvedColor(with: traitCollection).cgColor
      _ = height(at: bounds.width, position: true)
    }

    func height(at width: CGFloat, position: Bool = false) -> CGFloat {
      let body = max(1, width - 24)
      let column = max(1, body - 28)
      var top: CGFloat = 12
      if position { icon.frame = CGRect(x: rtl ? width - 32 : 12, y: top, width: 20, height: 20) }
      for label in [title, message] where !label.isHidden {
        let height = label.authHeight(at: column)
        if position {
          label.frame = CGRect(x: rtl ? 12 : 40, y: top, width: column, height: height)
        }
        top += height + 4
      }
      top = max(top, 36)
      if !reason.isHidden {
        let height = source.authHeight(at: body)
        if position { source.frame = CGRect(x: 12, y: top + 4, width: body, height: height) }
        top += height + 8
        let size = reason.sizeThatFits(CGSize(width: body, height: .greatestFiniteMagnitude))
        if position { reason.frame = CGRect(x: 12, y: top, width: body, height: size.height) }
        top += size.height + 4
      }
      if !retryButton.isHidden {
        let size = retryButton.size(at: body)
        if position {
          retryButton.frame = CGRect(
            origin: CGPoint(x: rtl ? 12 : width - size.width - 12, y: top + 4), size: size)
        }
        top += size.height + 8
      }
      return top + 8
    }
  }
#endif
