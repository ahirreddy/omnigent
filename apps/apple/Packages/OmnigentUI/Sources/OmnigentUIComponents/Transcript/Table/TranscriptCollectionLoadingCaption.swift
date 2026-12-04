#if os(iOS)
  import UIKit

  /// Progress while the selected conversation reads its saved or remote history.
  final class TranscriptCollectionLoadingCaption: UIView {
    private let indicator = UIActivityIndicatorView(style: .medium)
    private let label = UILabel()

    init() {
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

    func arrange(width: CGFloat, traits: UITraitCollection) -> CGFloat {
      let base = indicator.intrinsicContentSize.width
      let side = UIFontMetrics(forTextStyle: .body).scaledValue(for: base, compatibleWith: traits)
      indicator.bounds = CGRect(x: 0, y: 0, width: base, height: base)
      indicator.center = CGPoint(x: width / 2, y: side / 2)
      indicator.transform = CGAffineTransform(scaleX: side / base, y: side / base)

      let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits)
      label.font = font
      let size = label.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
      label.frame = CGRect(x: 0, y: side + font.capHeight / 2, width: width, height: size.height)
      return ceil(label.frame.maxY)
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window == nil { indicator.stopAnimating() } else { indicator.startAnimating() }
    }
  }
#endif
