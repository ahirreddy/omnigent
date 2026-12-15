#if os(iOS)
  import OmnigentPlatform
  import UIKit

  final class MobileDiffCodeCell: UICollectionViewCell {
    let leading = MobilePatchLineView()
    private var trailing: MobilePatchLineView?
    private var divider: UIView?
    private var rightToLeft = false

    override init(frame: CGRect) {
      super.init(frame: frame)
      contentView.addSubview(leading)
    }
    required init?(coder: NSCoder) { nil }

    func show(
      _ face: PatchLineFace, selection: MobilePatchSelection, scheme: InterfaceScheme, rtl: Bool,
      highlight: Range<Int>? = nil, review: PatchLineReview? = nil
    ) {
      rightToLeft = rtl
      leading.selection = selection
      leading.updateReview(review)
      leading.show(face, highlight: highlight, scheme: scheme, rightToLeft: rtl)
    }

    func showPair(
      _ left: SplitCell?, _ right: SplitCell?, selection: MobilePatchSelection,
      scheme: InterfaceScheme, rtl: Bool, highlight: SplitHighlight? = nil,
      leftReview: PatchLineReview? = nil, rightReview: PatchLineReview? = nil
    ) {
      show(
        .side(left), selection: selection, scheme: scheme, rtl: rtl,
        highlight: highlight?.side == .old ? highlight?.range : nil, review: leftReview)
      if trailing == nil {
        let side = MobilePatchLineView()
        contentView.addSubview(side)
        trailing = side
        let rule = UIView()
        rule.backgroundColor = .separator
        contentView.addSubview(rule)
        divider = rule
      }
      trailing?.selection = selection
      trailing?.updateReview(rightReview)
      trailing?.show(
        .side(right), highlight: highlight?.side == .new ? highlight?.range : nil,
        scheme: scheme, rightToLeft: rtl)
      setNeedsLayout()
    }

    override func prepareForReuse() {
      super.prepareForReuse()
      leading.endSelection()
      trailing?.endSelection()
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let bounds = contentView.bounds
      guard let trailing else {
        leading.frame = bounds
        return
      }
      let center = floor(bounds.width / 2)
      let first = CGRect(x: 0, y: 0, width: center, height: bounds.height)
      let second = CGRect(
        x: center + 1, y: 0, width: max(0, bounds.width - center - 1), height: bounds.height)
      leading.frame = rightToLeft ? second : first
      trailing.frame = rightToLeft ? first : second
      divider?.frame = CGRect(x: center, y: 0, width: 1, height: bounds.height)
    }
  }

  final class MobileDiffHunkCell: UICollectionViewCell {
    private let title = UILabel()
    private let marker = UIView()
    private var rightToLeft = false

    override init(frame: CGRect) {
      super.init(frame: frame)
      title.textColor = .secondaryLabel
      title.lineBreakMode = .byTruncatingTail
      title.isAccessibilityElement = false
      contentView.addSubview(title)
      contentView.addSubview(marker)
      isAccessibilityElement = true
      accessibilityTraits = [.header, .staticText]
    }
    required init?(coder: NSCoder) { nil }

    func show(_ text: String, current: Bool, scheme: InterfaceScheme, rtl: Bool) {
      title.text = text
      title.font = CodeTypography.shared.nativeFont(size: 11)
      title.textAlignment = rtl ? .right : .left
      accessibilityLabel = text
      contentView.backgroundColor = WorkspaceTheme.hunkBackground(scheme)
      marker.backgroundColor = tintColor
      marker.isHidden = !current
      rightToLeft = rtl
      setNeedsLayout()
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let bounds = contentView.bounds
      title.frame = bounds.insetBy(dx: 10, dy: 0)
      marker.frame = CGRect(
        x: rightToLeft ? bounds.width - 3 : 0, y: 0, width: 3, height: bounds.height)
    }
  }
#endif
