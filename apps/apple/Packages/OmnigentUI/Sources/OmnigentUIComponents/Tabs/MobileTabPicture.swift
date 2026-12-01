#if os(iOS)
  import SwiftUI
  import UIKit

  /// A card and its zoom read only the last permitted capture in this window.
  final class MobileTabPicture: UIView {
    private let image = UIImageView()
    private let icon = UIImageView()
    private let title = UILabel()
    var cached: CGImage? { image.image?.cgImage }
    private var kind: TabKind?

    override init(frame: CGRect) {
      super.init(frame: frame)
      clipsToBounds = true
      layer.cornerCurve = .continuous
      isUserInteractionEnabled = false
      accessibilityElementsHidden = true
      icon.contentMode = .scaleAspectFit
      icon.tintColor = .secondaryLabel
      title.textAlignment = .center
      title.numberOfLines = 2
      title.font = .preferredFont(forTextStyle: .caption1)
      title.adjustsFontForContentSizeCategory = true
      title.textColor = .secondaryLabel
      for child in [image, icon, title] { addSubview(child) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static func capture(_ tab: TabItemState, in environment: EnvironmentValues) -> CGImage? {
      guard tab.kind.allowsOverviewPicture, tab.viewMode != .terminal else { return nil }
      return environment.tabPreviewCapture?.image(for: tab.id)
    }

    func show(_ tab: TabItemState, capture: CGImage?, environment: EnvironmentValues) {
      if cached !== capture {
        image.image = capture.map { UIImage(cgImage: $0) }
      }
      if tab.kind != kind {
        kind = tab.kind
        icon.image = UIImage(
          systemName: tab.kind.systemImage,
          withConfiguration: UIImage.SymbolConfiguration(textStyle: .largeTitle))
      }
      title.text = tab.displayTitle
      icon.isHidden = capture != nil
      title.isHidden = capture != nil
      backgroundColor = UIColor(ThemeColor.surface.resolve(in: environment))
      setNeedsLayout()
    }

    func clear() {
      image.image = nil
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      if let captured = image.image {
        let scale = max(bounds.width / captured.size.width, bounds.height / captured.size.height)
        let size = CGSize(width: captured.size.width * scale, height: captured.size.height * scale)
        image.frame = CGRect(
          x: (bounds.width - size.width) / 2, y: 0, width: size.width, height: size.height)
      } else {
        let symbol = UIFont.preferredFont(
          forTextStyle: .largeTitle, compatibleWith: traitCollection
        ).pointSize
        let width = max(0, bounds.width - 16)
        let size = title.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        let top = bounds.midY - (symbol + Theme.Spacing.small + size.height) / 2
        icon.frame = CGRect(x: bounds.midX - symbol / 2, y: top, width: symbol, height: symbol)
        title.frame = CGRect(
          x: bounds.midX - width / 2, y: icon.frame.maxY + Theme.Spacing.small, width: width,
          height: size.height)
      }
    }
  }

  final class MobileTabGridZoom {
    private weak var original: MobileTabPicture?
    private var overlay: MobileTabPicture?
    private var animator: UIViewPropertyAnimator?

    func cancel() {
      animator?.stopAnimation(true)
      animator = nil
      original?.isHidden = false
      original = nil
      overlay?.removeFromSuperview()
      overlay = nil
    }

    func run(
      _ tab: TabItemState, cell: MobileTabGridCell,
      environment: EnvironmentValues, opening: Bool, completion: @escaping () -> Void
    ) {
      guard let window = cell.window else {
        completion()
        return
      }
      let thumbnail = cell.picture
      let frame = thumbnail.convert(thumbnail.bounds, to: window)
      guard !frame.isEmpty else {
        completion()
        return
      }
      let snapshot = MobileTabPicture(frame: opening ? window.bounds : frame)
      snapshot.show(
        tab, capture: MobileTabPicture.capture(tab, in: environment), environment: environment)
      snapshot.layer.cornerRadius = opening ? 0 : MobileTabGridCell.corner
      window.addSubview(snapshot)
      snapshot.layoutIfNeeded()
      thumbnail.isHidden = true
      original = thumbnail
      overlay = snapshot
      let animation = UIViewPropertyAnimator(duration: opening ? 0.35 : 0.3, dampingRatio: 0.92) {
        snapshot.frame = opening ? frame : window.bounds
        snapshot.layer.cornerRadius = opening ? MobileTabGridCell.corner : 0
        snapshot.layoutIfNeeded()
      }
      animator = animation
      animation.addCompletion { [weak self] _ in
        self?.original?.isHidden = false
        snapshot.removeFromSuperview()
        self?.overlay = nil
        self?.original = nil
        self?.animator = nil
        completion()
      }
      animation.startAnimation()
    }
  }
#endif
