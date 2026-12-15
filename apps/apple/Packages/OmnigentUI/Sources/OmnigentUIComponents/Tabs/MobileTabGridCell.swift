#if os(iOS)
  import OmnigentPlatform
  import UIKit

  final class MobileTabGridCell: UICollectionViewCell {
    static let corner: CGFloat = 16
    let picture = MobileTabPicture()
    let closeButton = UIButton(type: .system)
    private let shadow = UIView()
    private let caption = UIStackView()
    private let pane = UILabel()
    private let icon = MobileTabIcon()
    private let title = UILabel()
    private lazy var openButton: UIButton = {
      let button = TouchPrimaryActionButton(type: .custom)
      button.addTarget(self, action: #selector(openTapped), for: .primaryActionTriggered)
      button.accessibilityCustomActionsBlock = { [weak self] in
        guard let self, let id = tabID else { return [] }
        return accessibleCommands?().map { item in
          UIAccessibilityCustomAction(name: item.title) { [weak self] _ in
            guard self?.tabID == id else { return false }
            item.run()
            return true
          }
        }
      }
      return button
    }()
    private struct Display: Equatable {
      let tab: TabItemState
      let selected: Bool
      let scheme: InterfaceScheme
      let contrast: InterfaceContrast
      let theme: OmnigentTheme
    }

    private var display: Display?
    var tabID: String? { display?.tab.id }
    var open: (() -> Void)?
    var close: (() -> Void)?
    var accessibleCommands: (() -> [TabMenuEntry.Item])?

    override init(frame: CGRect) {
      super.init(frame: frame)
      isAccessibilityElement = false
      shadow.isUserInteractionEnabled = false
      shadow.layer.shadowColor = UIColor.black.cgColor
      shadow.layer.shadowOpacity = 0.15
      shadow.layer.shadowRadius = 6
      shadow.layer.shadowOffset = CGSize(width: 0, height: 2)
      picture.layer.cornerRadius = Self.corner
      shadow.addSubview(picture)
      pane.backgroundColor = .quaternarySystemFill
      pane.font = .preferredFont(forTextStyle: .caption2)
      pane.adjustsFontForContentSizeCategory = true
      pane.layer.cornerRadius = 3
      pane.layer.masksToBounds = true
      pane.textAlignment = .center
      pane.setContentCompressionResistancePriority(.required, for: .horizontal)
      title.font = .preferredFont(forTextStyle: .caption1)
      title.adjustsFontForContentSizeCategory = true
      title.lineBreakMode = .byTruncatingTail
      caption.axis = .horizontal
      caption.alignment = .center
      caption.spacing = Theme.Spacing.extraSmall
      caption.isUserInteractionEnabled = false
      for child in [pane, icon, title] { caption.addArrangedSubview(child) }
      var config = UIButton.Configuration.plain()
      config.image = UIImage(
        systemName: "xmark",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .bold))
      config.baseForegroundColor = .label
      config.contentInsets = .zero
      config.background.visualEffect = UIBlurEffect(style: .regular)
      config.background.cornerRadius = 12
      config.background.backgroundInsets = NSDirectionalEdgeInsets(
        top: 10, leading: 10, bottom: 10, trailing: 10)
      closeButton.configuration = config
      closeButton.addTarget(self, action: #selector(closeTapped), for: .primaryActionTriggered)
      caption.accessibilityElementsHidden = true
      shadow.accessibilityElementsHidden = true
      for child in [openButton, shadow, caption, closeButton] { contentView.addSubview(child) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func apply(_ tab: TabItemState, selected: Bool, environment: NativeViewContext) {
      let next = Display(
        tab: tab, selected: selected, scheme: environment.colorScheme,
        contrast: environment.colorSchemeContrast, theme: environment.omnigentTheme)
      let capture = MobileTabPicture.capture(tab, in: environment)
      guard display != next || picture.cached !== capture else { return }
      if tabID != tab.id { picture.isHidden = false }
      display = next
      title.text = tab.displayTitle
      picture.show(tab, capture: capture, environment: environment)
      picture.layer.borderWidth = selected ? 3 : 0
      picture.layer.borderColor = tintColor.cgColor
      icon.apply(tab, selected: selected, environment: environment)
      pane.isHidden = tab.paneNumber == nil
      pane.text = tab.paneNumber.map { " \($0) " }
      closeButton.isHidden = !tab.isClosable
      closeButton.accessibilityLabel = "Close \(tab.displayTitle)"
      closeButton.accessibilityIdentifier = "tab-overview-close-\(tab.id)"
      openButton.accessibilityIdentifier = "tab-overview-row-\(tab.id)"
      openButton.accessibilityLabel = [tab.paneNumber.map { "Pane \($0)" }, tab.displayTitle]
        .compactMap(\.self).joined(separator: ", ")
      openButton.accessibilityTraits = selected ? [.button, .selected] : [.button]
      openButton.accessibilityValue = selected ? "Selected" : nil
      accessibilityElements = tab.isClosable ? [openButton, closeButton] : [openButton]
      setNeedsLayout()
    }

    override func tintColorDidChange() {
      super.tintColorDidChange()
      picture.layer.borderColor = tintColor.cgColor
    }

    override func prepareForReuse() {
      super.prepareForReuse()
      display = nil
      picture.clear()
      picture.isHidden = false
      open = nil
      close = nil
      accessibleCommands = nil
      accessibilityElements = []
    }

    @objc private func openTapped() { open?() }
    @objc private func closeTapped() { close?() }

    override func layoutSubviews() {
      super.layoutSubviews()
      let bounds = contentView.bounds
      let height = max(16, ceil(title.font.lineHeight))
      shadow.frame = CGRect(
        x: 0, y: 0, width: bounds.width,
        height: max(0, bounds.height - height - Theme.Spacing.small))
      picture.frame = shadow.bounds
      shadow.layer.shadowPath =
        UIBezierPath(roundedRect: shadow.bounds, cornerRadius: Self.corner).cgPath
      let width = min(
        max(0, bounds.width - 2 * Theme.Spacing.extraSmall),
        caption.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width)
      caption.frame = CGRect(
        x: (bounds.width - width) / 2, y: bounds.height - height, width: width, height: height)
      let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
      closeButton.frame = CGRect(x: rtl ? 0 : bounds.maxX - 44, y: 0, width: 44, height: 44)
      openButton.frame = bounds
    }
  }
#endif
