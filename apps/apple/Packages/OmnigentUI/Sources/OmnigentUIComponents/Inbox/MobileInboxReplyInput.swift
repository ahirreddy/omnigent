#if os(iOS)
  import UIKit

  /// A growing reply field. TextKit keeps the insertion point visible beyond six lines.
  final class MobileInboxReplyInput: UITextView {
    private let hint = UILabel()
    private var measuredWidth: CGFloat = 0
    private var reportedHeight: CGFloat = 0
    var heightChanged: (() -> Void)?
    var submit: (() -> Void)?

    override init(frame: CGRect, textContainer: NSTextContainer?) {
      super.init(frame: frame, textContainer: textContainer)
      font = .preferredFont(forTextStyle: .body)
      adjustsFontForContentSizeCategory = true
      backgroundColor = .secondarySystemBackground
      layer.cornerRadius = Theme.Radius.small
      textContainerInset = UIEdgeInsets(top: 8, left: 5, bottom: 8, right: 5)
      hint.isAccessibilityElement = false
      hint.font = font
      hint.adjustsFontForContentSizeCategory = true
      hint.textColor = .placeholderText
      hint.translatesAutoresizingMaskIntoConstraints = false
      addSubview(hint)
      NSLayoutConstraint.activate([
        hint.leadingAnchor.constraint(equalTo: frameLayoutGuide.leadingAnchor, constant: 10),
        hint.trailingAnchor.constraint(
          lessThanOrEqualTo: frameLayoutGuide.trailingAnchor, constant: -10),
        hint.topAnchor.constraint(equalTo: frameLayoutGuide.topAnchor, constant: 8),
      ])
      setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func setHint(_ label: String) {
      hint.text = label
      accessibilityLabel = label
    }

    func textChanged() {
      hint.isHidden = !text.isEmpty
      updateHeight()
    }

    private func updateHeight() {
      let height = intrinsicContentSize.height
      guard height != reportedHeight else { return }
      let wasMeasured = reportedHeight > 0
      reportedHeight = height
      invalidateIntrinsicContentSize()
      if wasMeasured { heightChanged?() }
    }

    override var intrinsicContentSize: CGSize {
      let line = font?.lineHeight ?? UIFont.preferredFont(forTextStyle: .body).lineHeight
      let inset = textContainerInset.top + textContainerInset.bottom
      let content =
        bounds.width > 0
        ? sizeThatFits(CGSize(width: bounds.width, height: .greatestFiniteMagnitude)).height
        : line + inset
      return CGSize(
        width: UIView.noIntrinsicMetric,
        height: ceil(min(line * 6 + inset, max(line + inset, content))))
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      if bounds.width != measuredWidth {
        measuredWidth = bounds.width
        updateHeight()
      }
    }

    override var keyCommands: [UIKeyCommand] {
      let send = UIKeyCommand(input: "\r", modifierFlags: .command, action: #selector(sendReply))
      send.discoverabilityTitle = String(localized: "Send reply")
      send.wantsPriorityOverSystemBehavior = true
      return (super.keyCommands ?? []) + [send]
    }

    @objc private func sendReply() {
      if isEditable, markedTextRange == nil { submit?() }
    }
  }
#endif
