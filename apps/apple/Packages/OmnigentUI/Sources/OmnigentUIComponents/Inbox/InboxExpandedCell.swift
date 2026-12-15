import OmnigentPlatform

#if os(macOS)
  import AppKit

  final class MacInboxExpandedCell: NSTableCellView {
    private let detail = InboxExpandedContent(frame: .zero)
    private lazy var measuredHeight = heightAnchor.constraint(equalToConstant: 1)
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      addSubview(detail)
      measuredHeight.isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func prepareForReuse() {
      super.prepareForReuse()
      detail.sizeDidChange = nil
      detail.clear()
    }

    func show(_ row: InboxRow, environment: NativeViewContext, width: CGFloat) {
      setAccessibilityIdentifier("inbox-detail-\(row.item.id)")
      detail.sizeDidChange = nil
      detail.show(row, in: environment.setting(\.presentationAnchor, self))
      measure(width)
      detail.sizeDidChange = { [weak self] in
        guard let self else { return }
        self.measure(self.detail.frame.width)
      }
    }

    func measure(_ width: CGFloat) {
      guard width > 1 else { return }
      let height = ceil(detail.contentSizeThatFits(width: width).height)
      detail.place(in: CGRect(x: 0, y: 0, width: width, height: height))
      if measuredHeight.constant != height { measuredHeight.constant = height }
    }
  }
#else
  import UIKit

  final class MobileInboxExpandedCell: UITableViewCell {
    private let detail = InboxExpandedContent(frame: .zero)
    var resize: (() -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      backgroundColor = .clear
      selectionStyle = .none
      contentView.addSubview(detail)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func prepareForReuse() {
      super.prepareForReuse()
      resize = nil
      detail.sizeDidChange = nil
      detail.clear()
    }

    func show(_ row: InboxRow, in context: NativeViewContext, width: CGFloat) {
      detail.sizeDidChange = nil
      detail.show(row, in: context.setting(\.presentationAnchor, self))
      detail.sizeDidChange = { [weak self] in self?.resize?() }
      if window != nil, detail.contentSizeThatFits(width: width).height != bounds.height {
        resize?()
      }
      setNeedsLayout()
    }

    override func systemLayoutSizeFitting(
      _ targetSize: CGSize,
      withHorizontalFittingPriority horizontalFittingPriority: UILayoutPriority,
      verticalFittingPriority: UILayoutPriority
    ) -> CGSize {
      detail.contentSizeThatFits(width: targetSize.width)
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      detail.place(in: contentView.bounds)
    }
  }
#endif
