#if os(iOS)
  import UIKit

  final class MobilePaletteStatusCell: UITableViewCell {
    private let progress = UIActivityIndicatorView(style: .medium)
    private let warning = UIImageView(image: UIImage(systemName: "exclamationmark.triangle"))
    private let message = UILabel()
    private let detail = UILabel()
    private let button = TouchPrimaryActionButton(type: .system)
    private let labels = UIStackView()
    private var trailing: NSLayoutConstraint?
    private var content: PaletteSearchStatus.Content?
    private var action: (() -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      selectionStyle = .none
      backgroundColor = .clear
      isAccessibilityElement = false
      progress.isAccessibilityElement = false
      warning.isAccessibilityElement = false
      warning.tintColor = .secondaryLabel
      warning.contentMode = .scaleAspectFit
      warning.preferredSymbolConfiguration = .init(textStyle: .callout)
      warning.adjustsImageSizeForAccessibilityContentSizeCategory = true
      message.font = .preferredFont(forTextStyle: .callout)
      message.numberOfLines = 0
      detail.font = .preferredFont(forTextStyle: .caption1)
      detail.numberOfLines = 2
      labels.axis = .vertical
      labels.alignment = .leading
      labels.spacing = Theme.Spacing.tiny
      for label in [message, detail] {
        label.textColor = .secondaryLabel
        label.adjustsFontForContentSizeCategory = true
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        labels.addArrangedSubview(label)
      }
      button.titleLabel?.font = .preferredFont(forTextStyle: .callout)
      button.titleLabel?.adjustsFontForContentSizeCategory = true
      button.setContentHuggingPriority(.required, for: .horizontal)
      button.setContentCompressionResistancePriority(.required, for: .horizontal)
      button.addTarget(self, action: #selector(activate), for: .primaryActionTriggered)
      let line = UIStackView(arrangedSubviews: [progress, warning, labels, button])
      line.spacing = Theme.Spacing.small
      line.alignment = .center
      line.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(line)
      let margins = contentView.layoutMarginsGuide
      trailing = line.trailingAnchor.constraint(equalTo: margins.trailingAnchor)
      NSLayoutConstraint.activate([
        line.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
        line.trailingAnchor.constraint(lessThanOrEqualTo: margins.trailingAnchor),
        line.topAnchor.constraint(equalTo: margins.topAnchor, constant: Theme.Spacing.small),
        line.bottomAnchor.constraint(equalTo: margins.bottomAnchor, constant: -Theme.Spacing.small),
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ status: PaletteSearchStatus) {
      action = status.action
      let next = status.content
      guard content != next else { return }
      content = next
      message.accessibilityIdentifier = next == .searching ? "palette-searching" : nil
      message.text = next.message
      labels.isHidden = next.message == nil
      warning.isHidden = next.failure == nil
      detail.isHidden = next.failure == nil
      detail.text = next.failure
      trailing?.isActive = next.failure != nil
      button.isHidden = next.button == nil
      button.setTitle(next.button?.title, for: .normal)
      button.accessibilityIdentifier = next.button?.identifier
      updateProgress()
      invalidateIntrinsicContentSize()
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      updateProgress()
    }

    private func updateProgress() {
      if content == .searching, window != nil {
        progress.startAnimating()
      } else {
        progress.stopAnimating()
      }
    }

    @objc private func activate() { action?() }
  }
#endif
