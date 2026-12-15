#if os(iOS)
  public import UIKit

  extension BrowserAddressDisplay {
    /// The compact address shared by local and remote tabs while the field isn't being edited.
    @MainActor public func buttonConfiguration(collapsed: Bool = false) -> UIButton.Configuration {
      var config = UIButton.Configuration.plain()
      config.title = isEmpty ? "Search or enter website" : domain
      config.baseForegroundColor = isEmpty ? .secondaryLabel : .label
      config.contentInsets = .zero
      config.titleLineBreakMode = .byTruncatingMiddle
      config.titleTextAttributesTransformer = .init { attributes in
        var result = attributes
        result.font = .preferredFont(forTextStyle: collapsed ? .footnote : .headline)
        return result
      }
      config.imagePadding = 4
      if isEmpty {
        config.image = UIImage(systemName: "magnifyingglass")
      } else if isSecure {
        let symbol = UIImage.SymbolConfiguration(textStyle: .caption1)
        config.image = UIImage(systemName: "lock.fill", withConfiguration: symbol)?
          .withTintColor(.secondaryLabel, renderingMode: .alwaysOriginal)
      }
      return config
    }
  }

  /// A slim loading indicator along the bottom of the address field.
  public final class BrowserLoadingProgress: UIProgressView {
    /// The identifier distinguishes the local and remote toolbars.
    public init(identifier: String) {
      super.init(frame: .zero)
      accessibilityIdentifier = identifier
      accessibilityLabel = "Loading"
      trackTintColor = .clear
      isUserInteractionEnabled = false
      isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    /// Show at least a sliver, even before the engine has estimated progress.
    public func update(loading: Bool, progress: Double) {
      let fraction = progress.isFinite ? min(1, max(0, progress)) : 0
      setProgress(
        loading ? Float(max(0.05, fraction)) : 0,
        animated: loading && !isHidden && !UIAccessibility.isReduceMotionEnabled)
      isHidden = !loading
      accessibilityValue = fraction.formatted(.percent.precision(.fractionLength(0)))
    }
  }
#endif
