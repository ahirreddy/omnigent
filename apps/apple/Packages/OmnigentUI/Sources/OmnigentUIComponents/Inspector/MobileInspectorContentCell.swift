#if os(iOS)
  import OmnigentPlatform
  import UIKit

  final class MobileInspectorContentCell: UITableViewCell {
    private let slot = NativeSlot(frame: .zero)
    var content: NativeView? { slot.content }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      selectionStyle = .none
      backgroundColor = .clear
      contentView.addSubview(slot)
      slot.sizeDidChange = { [weak self] in self?.contentView.invalidateIntrinsicContentSize() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(_ view: NativeView?) { slot.content = view }

    override func layoutSubviews() {
      super.layoutSubviews()
      slot.place(in: contentView.bounds)
    }

    override func systemLayoutSizeFitting(
      _ targetSize: CGSize, withHorizontalFittingPriority horizontal: UILayoutPriority,
      verticalFittingPriority vertical: UILayoutPriority
    ) -> CGSize {
      let height = slot.preferredSize(in: .init(width: targetSize.width)).height
      return CGSize(width: targetSize.width, height: ceil(height))
    }
  }
#endif
