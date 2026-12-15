#if os(iOS)
  import OmnigentPlatform
  import UIKit

  /// Progress while the selected conversation reads its saved or remote history.
  final class TranscriptCollectionLoadingCaption: NativeLayoutView {
    private let indicator = UIActivityIndicatorView(style: .medium)
    private let label = UILabel()

    var category: UIContentSizeCategory {
      didSet {
        if category != oldValue { requestLayout() }
      }
    }

    init(category: UIContentSizeCategory) {
      self.category = category
      super.init(frame: .zero)
      indicator.hidesWhenStopped = false
      indicator.isAccessibilityElement = true
      indicator.accessibilityLabel = EmptyTranscriptView.loadingTitle
      indicator.accessibilityIdentifier = EmptyTranscriptView.loadingIdentifier
      label.isAccessibilityElement = false
      label.numberOfLines = 0
      label.textAlignment = .center
      label.textColor = .secondaryLabel
      label.text = EmptyTranscriptView.loadingTitle
      addSubview(indicator)
      addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      let width = limit.width ?? bounds.width
      return CGSize(width: width, height: measure(width: width, placing: false))
    }

    override func arrange(in rect: CGRect) {
      _ = measure(width: rect.width, placing: true)
    }

    private func measure(width: CGFloat, placing: Bool) -> CGFloat {
      let traits = UITraitCollection(preferredContentSizeCategory: category)
      let base = indicator.intrinsicContentSize.width
      let side = min(
        width, UIFontMetrics(forTextStyle: .body).scaledValue(for: base, compatibleWith: traits))
      let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits)
      if label.font != font { label.font = font }
      let size = label.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
      let top = side + font.capHeight / 2
      if placing {
        indicator.bounds = CGRect(x: 0, y: 0, width: base, height: base)
        indicator.center = CGPoint(x: width / 2, y: side / 2)
        indicator.transform = CGAffineTransform(scaleX: side / base, y: side / base)
        label.frame = CGRect(x: 0, y: top, width: width, height: size.height)
      }
      return ceil(top + size.height)
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window == nil { indicator.stopAnimating() } else { indicator.startAnimating() }
    }
  }
#endif
