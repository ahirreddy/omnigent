#if os(iOS)
  import OmnigentPlatform
  import UIKit

  final class MobileStackedAccessoryCell: UICollectionViewCell {
    private var row: WorkspaceSurface?
    private var viewport: CGFloat = 0
    var measured: ((CGFloat) -> Void)?

    func show(_ entry: StackedDiffEntry, model: StackedDiffPage, context: NativeViewContext) {
      viewport = model.width
      if case .gap(let path, let gap, let title, let hidden) = entry.row {
        let controls = row as? MobileStackedGap ?? MobileStackedGap(frame: .zero)
        let info = DiffGapPresentation(gap: gap, header: title, hidden: hidden)
        controls.show(path, gap: gap, info: info, model: model, context: context)
        install(controls)
      } else {
        let review = row as? StackedReviewRow ?? StackedReviewRow(frame: .zero)
        review.show(entry, model: model, context: context)
        install(review)
      }
      setNeedsLayout()
      measure()
    }

    private func install(_ view: WorkspaceSurface) {
      guard view !== row else { return }
      row?.removeFromSuperview()
      row = view
      contentView.addSubview(view)
      view.sizeDidChange = { [weak self] in self?.measure() }
    }

    private func measure() {
      guard let row else { return }
      measured?(max(1, ceil(row.preferredSize(in: .init(width: viewport)).height)))
    }

    override func prepareForReuse() {
      super.prepareForReuse()
      measured = nil
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      guard let row else { return }
      let width = min(viewport, bounds.width)
      row.place(x: row.rtl ? bounds.width - width : 0, y: 0, width: width, height: bounds.height)
    }
  }

  private final class MobileStackedGap: WorkspaceSurface {
    private let label = WorkspaceLabel(secondary: true, lines: 1)
    private let failure = WorkspaceLabel(style: .caption, lines: 1)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var buttons: [DiffExpansion: WorkspaceButton] = [:]
    private var directions: [DiffExpansion] = []

    override init(frame: CGRect) {
      super.init(frame: frame)
      failure.textColor = .systemRed
      addSubview(label)
      addSubview(failure)
      addSubview(spinner)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(
      _ path: String, gap: DiffGap, info: DiffGapPresentation,
      model: StackedDiffPage, context: NativeViewContext
    ) {
      use(context)
      let state = model.content.context[path]
      let loading = state?.isLoading == true
      backgroundColor = WorkspaceTheme.hunkBackground(context.colorScheme)
      label.value = info.label
      label.font = CodeTypography.shared.nativeFont(size: 11)
      failure.value = state?.failure ?? ""
      if loading { spinner.startAnimating() } else { spinner.stopAnimating() }
      let expand = model.actions.expand
      directions = loading || expand == nil ? [] : info.expansions
      for (direction, button) in buttons { button.isHidden = !directions.contains(direction) }
      for direction in directions {
        let button =
          buttons[direction]
          ?? WorkspaceButton(
            direction.label, symbol: direction.symbol, iconOnly: true)
        button.accessibilityHint = direction.help
        button.invoke = { expand?(path, gap, direction) }
        button.isEnabled = context.isEnabled
        if buttons[direction] == nil {
          addSubview(button)
          buttons[direction] = button
        }
      }
    }

    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      CGSize(width: limit.width ?? bounds.width, height: max(44, WorkspaceTheme.lineHeight))
    }

    override func placeContents() {
      let height = bounds.height
      var leading: CGFloat = 6
      for direction in directions {
        if let button = buttons[direction] {
          position(button, leading: leading, top: 0, width: 44, height: height)
          leading += 44
        }
      }
      if spinner.isAnimating {
        position(spinner, leading: leading, top: 0, width: 36, height: height)
        leading += 36
      }
      let available = max(0, bounds.width - leading - 8)
      let errorWidth =
        failure.value.isEmpty ? 0 : min(available / 2, failure.intrinsicContentSize.width)
      position(label, leading: leading, top: 0, width: available - errorWidth - 6, height: height)
      position(
        failure, leading: leading + available - errorWidth, top: 0, width: errorWidth,
        height: height)
    }
  }
#endif
