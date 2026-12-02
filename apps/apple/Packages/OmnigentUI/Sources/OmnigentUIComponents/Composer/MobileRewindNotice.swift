#if os(iOS)
  import SwiftUI
  import UIKit

  final class MobileRewindNotice: UIView {
    private let progress = UIActivityIndicatorView(style: .medium)
    private let warning = UIImageView(image: UIImage(systemName: "exclamationmark.triangle.fill"))
    private let label = UILabel()

    override init(frame: CGRect) {
      super.init(frame: frame)
      isAccessibilityElement = true
      accessibilityTraits = .staticText
      label.font = .preferredFont(forTextStyle: .callout)
      label.adjustsFontForContentSizeCategory = true
      label.numberOfLines = 0
      warning.preferredSymbolConfiguration = .init(textStyle: .callout)
      warning.adjustsImageSizeForAccessibilityContentSizeCategory = true
      warning.setContentCompressionResistancePriority(.required, for: .horizontal)
      let row = UIStackView(arrangedSubviews: [progress, warning, label])
      row.spacing = Theme.Spacing.small
      row.alignment = .center
      row.translatesAutoresizingMaskIntoConstraints = false
      addSubview(row)
      NSLayoutConstraint.activate([
        row.centerXAnchor.constraint(equalTo: centerXAnchor),
        row.centerYAnchor.constraint(equalTo: centerYAnchor),
        row.leadingAnchor.constraint(greaterThanOrEqualTo: layoutMarginsGuide.leadingAnchor),
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(_ notice: RewindPickerNotice, environment: EnvironmentValues) {
      let color: UIColor =
        notice.failure ? UIColor(Theme.failure.resolve(in: environment)) : .secondaryLabel
      if label.textColor != color {
        label.textColor = color
        warning.tintColor = color
      }
      if label.text != notice.text {
        label.text = notice.text
        accessibilityLabel = notice.text
      }
      warning.isHidden = !notice.failure
      if notice.failure && progress.isAnimating { progress.stopAnimating() }
      if !notice.failure && !progress.isAnimating { progress.startAnimating() }
    }
  }
#endif
