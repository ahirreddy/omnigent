#if os(iOS)
  import OmnigentPlatform
  import UIKit

  extension TranscriptTableHeader {
    var usesNativeCollectionHeader: Bool {
      usesNativeHistoryCell || (isCLI && plan != nil && superseded == nil && empty == nil)
    }
  }

  /// The history action, progress and inline CLI plan at the top of a collection transcript.
  final class TranscriptCollectionHistoryView: UIView, TranscriptCollectionRowView {
    private typealias History = TranscriptTableHeader.History
    private var hydration: TranscriptCollectionLoadingCaption?
    private let style: TranscriptCollectionTextStyle
    private let loadOlder: () -> Void
    private var history = History.none
    private var styleSerial = -1
    private var height: CGFloat = 0
    private var plan: MobilePlanCardView?
    var sizeChanged: ((TranscriptCollectionHistoryView) -> Void)?
    private(set) var shown: TranscriptTableShown?
    var kind: TranscriptTableCellKind? { .native(.header) }
    var rowView: UIView { self }

    private lazy var button: UIButton = {
      var configuration = UIButton.Configuration.plain()
      configuration.image = UIImage(systemName: History.loadSymbol)
      configuration.imagePadding = Theme.Spacing.small
      configuration.titleLineBreakMode = .byWordWrapping
      configuration.titleAlignment = .center
      let button = UIButton(configuration: configuration)
      button.accessibilityIdentifier = History.loadIdentifier
      button.accessibilityLabel = History.loadTitle
      button.addTarget(self, action: #selector(requestPage), for: .primaryActionTriggered)
      return button
    }()

    private lazy var progress: UIStackView = {
      let stack = UIStackView(arrangedSubviews: [spinner, caption])
      stack.axis = .vertical
      stack.alignment = .center
      stack.spacing = Theme.Spacing.small
      stack.isAccessibilityElement = true
      stack.accessibilityTraits = .staticText
      stack.accessibilityLabel = History.loadingTitle
      stack.accessibilityIdentifier = History.loadingIdentifier
      return stack
    }()

    private lazy var spinner: UIActivityIndicatorView = {
      let indicator = UIActivityIndicatorView(style: .medium)
      // Offscreen measurement reserves the same space as the animating indicator.
      indicator.hidesWhenStopped = false
      return indicator
    }()
    private lazy var caption: UILabel = {
      let label = UILabel()
      label.text = History.loadingTitle
      label.textColor = .secondaryLabel
      label.textAlignment = .center
      label.numberOfLines = 0
      return label
    }()

    init(style: TranscriptCollectionTextStyle, loadOlder: @escaping () -> Void) {
      self.style = style
      self.loadOlder = loadOlder
      super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      guard case .header(let header) = row.content, header.usesNativeCollectionHeader else {
        return
      }
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      let expanded = header.plan.map {
        style.disclosures.madeChoice(PlanCard.disclosureKey($0)) ?? false
      }
      guard next != shown || styleSerial != style.serial || expanded != plan?.expanded else {
        return
      }
      shown = next
      styleSerial = style.serial
      setHistory(header.history)
      height = TranscriptTableHeaderView.topPadding(isCLI: header.isCLI, hasHinge: style.hasHinge)
      if header.plan == nil {
        plan?.removeFromSuperview()
        plan = nil
      }
      if header.empty == nil {
        hydration?.removeFromSuperview()
        guard history != .none || header.plan != nil else { return }
      }
      let available = header.isCLI ? max(0, width) : style.metrics(width: width).columnWidth
      let category =
        style.environment.values.map { $0.dynamicTypeSize.category }
        ?? traitCollection.preferredContentSizeCategory
      let traits = UITraitCollection(preferredContentSizeCategory: category)
      if header.empty != nil {
        showHydration(width: width, available: available, traits: traits)
        return
      }
      if history != .none {
        showHistory(width: width, available: available, traits: traits, isCLI: header.isCLI)
      }
      if let section = header.plan, let expanded {
        showPlan(section, expanded: expanded, at: height, width: width, traits: traits)
      }
    }

    private func showPlan(
      _ section: EventSection, expanded: Bool, at top: CGFloat, width: CGFloat,
      traits: UITraitCollection
    ) {
      let card = plan ?? MobilePlanCardView(frame: .zero)
      if plan == nil {
        plan = card
        addSubview(card)
      }
      let values = style.environment.unobservedValues ?? NativeViewContext()
      let key = PlanCard.disclosureKey(section)
      card.update(section, expanded: expanded, environment: values) { [weak self, weak card] open in
        guard let self, let card, self.plan === card,
          self.style.environment.unobservedValues?.isEnabled != false
        else { return }
        self.style.disclosures.choice(key).isExpanded = open
        self.style.disclosures.changed()
        self.showPlan(section, expanded: open, at: top, width: width, traits: traits)
        self.sizeChanged?(self)
      }
      let points =
        style.cli?.text.points
        ?? UIFontMetrics(forTextStyle: .body).scaledValue(
          for: CGFloat(values.transcriptAppearance.fontSize), compatibleWith: traits)
      let column = TranscriptTableCLIColumn(
        rowWidth: width, points: points, layoutWidth: style.layoutWidth,
        maxWidth: style.maxWidth, scale: style.scale, hasHinge: style.hasHinge)
      let left =
        style.layoutDirection == .rightToLeft
        ? width - column.leading - column.width : column.leading
      card.frame = CGRect(origin: CGPoint(x: left, y: top), size: card.size(at: column.width))
      height = card.frame.maxY + TranscriptTableHeaderView.rowGap(isCLI: true)
    }

    private func showHistory(
      width: CGFloat, available: CGFloat, traits: UITraitCollection, isCLI: Bool
    ) {
      let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits)
      let view: UIView
      let size: CGSize
      if history == .offersOlder {
        var title = AttributedString(History.loadTitle)
        title.font = font
        button.configuration?.attributedTitle = title
        button.configuration?.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(
          font: font)
        view = button
        let fit = button.sizeThatFits(CGSize(width: available, height: .greatestFiniteMagnitude))
        size = CGSize(
          width: min(available, max(44, ceil(fit.width))), height: max(44, ceil(fit.height)))
      } else {
        caption.font = font
        view = progress
        size = progress.systemLayoutSizeFitting(
          CGSize(width: available, height: UIView.layoutFittingCompressedSize.height),
          withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
      }
      if view.superview == nil { addSubview(view) }
      view.frame = CGRect(
        x: floor((width - size.width) / 2), y: height, width: size.width, height: ceil(size.height))
      height = view.frame.maxY + TranscriptTableHeaderView.rowGap(isCLI: isCLI)
      updateAnimation()
    }

    private func showHydration(width: CGFloat, available: CGFloat, traits: UITraitCollection) {
      let category = traits.preferredContentSizeCategory
      let caption = hydration ?? TranscriptCollectionLoadingCaption(category: category)
      hydration = caption
      caption.category = category
      let size = caption.contentSizeThatFits(width: available).height
      if caption.superview == nil { addSubview(caption) }
      caption.frame = CGRect(
        x: floor((width - available) / 2), y: height + EmptyTranscriptView.loadingPadding,
        width: available, height: size)
      height =
        caption.frame.maxY + EmptyTranscriptView.loadingPadding
        + TranscriptTableHeaderView.rowGap(isCLI: false)
    }

    private func setHistory(_ control: History) {
      guard control != history else { return }
      switch history {
      case .offersOlder: button.removeFromSuperview()
      case .loading:
        spinner.stopAnimating()
        progress.removeFromSuperview()
      case .none: break
      }
      history = control
    }

    @objc private func requestPage() {
      if history == .offersOlder { loadOlder() }
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      updateAnimation()
    }

    private func updateAnimation() {
      guard history == .loading else { return }
      if window == nil { spinner.stopAnimating() } else { spinner.startAnimating() }
    }

    func idealHeight(at width: CGFloat) -> CGFloat { height }
    func didLeaveScreen() {}
  }
#endif
