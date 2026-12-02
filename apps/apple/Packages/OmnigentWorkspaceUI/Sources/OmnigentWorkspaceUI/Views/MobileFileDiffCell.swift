#if os(iOS)
  import SwiftUI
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
      _ face: PatchLineFace, selection: MobilePatchSelection, scheme: ColorScheme, rtl: Bool
    ) {
      rightToLeft = rtl
      leading.selection = selection
      leading.show(face, highlight: nil, scheme: scheme, rightToLeft: rtl)
    }

    func showPair(
      _ left: SplitCell?, _ right: SplitCell?, selection: MobilePatchSelection,
      scheme: ColorScheme, rtl: Bool
    ) {
      show(.side(left), selection: selection, scheme: scheme, rtl: rtl)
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
      trailing?.show(.side(right), highlight: nil, scheme: scheme, rightToLeft: rtl)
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

    func show(_ text: String, current: Bool, scheme: ColorScheme, rtl: Bool) {
      title.text = text
      title.font = CodeTypography.shared.nativeFont(size: 11)
      title.textAlignment = rtl ? .right : .left
      accessibilityLabel = text
      contentView.backgroundColor = UIColor(WorkspaceTheme.hunkBackground(scheme))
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
