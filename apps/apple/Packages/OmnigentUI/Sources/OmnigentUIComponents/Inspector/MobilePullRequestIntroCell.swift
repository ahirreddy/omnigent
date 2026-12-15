#if os(iOS)
  import OmnigentPlatform
  import UIKit

  final class MobilePullRequestIntroCell: UITableViewCell {
    let face = PullRequestIntroView()
    private let divider = UIView()
    private lazy var height = contentView.heightAnchor.constraint(equalToConstant: 1)
    private let inset = Theme.Spacing.medium

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      selectionStyle = .none
      backgroundColor = .clear
      divider.backgroundColor = .separator
      contentView.addSubview(face)
      contentView.addSubview(divider)
      height.priority = .defaultHigh
      height.isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ part: PullRequestSummaryIntro, in values: NativeViewContext, width: CGFloat) {
      face.show(part, in: values)
      if case .people = part { divider.isHidden = false } else { divider.isHidden = true }
      measure(width)
    }

    override func layoutSubviews() {
      if bounds.width > 0 { measure(bounds.width) }
      super.layoutSubviews()
    }

    private func measure(_ width: CGFloat) {
      let column = max(1, width - 2 * inset)
      face.frame = CGRect(
        x: inset, y: Theme.Spacing.small, width: column, height: face.height(for: column))
      var bottom = face.frame.maxY
      if !divider.isHidden {
        divider.frame = CGRect(
          x: inset, y: bottom + Theme.Spacing.large, width: column,
          height: 1 / max(1, traitCollection.displayScale))
        bottom = divider.frame.maxY
      }
      let size = ceil(bottom + Theme.Spacing.small)
      if height.constant != size { height.constant = size }
    }
  }
#endif
