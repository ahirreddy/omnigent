#if os(iOS)
  import OmnigentPlatform
  import UIKit

  extension UITableViewCell {
    fileprivate func installFooter(_ views: [UIView], spacing: CGFloat = 0) {
      isAccessibilityElement = false
      selectionStyle = .none
      backgroundConfiguration = .clear()
      for case let button as UIButton in views {
        button.isPointerInteractionEnabled = true
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        let target = button.heightAnchor.constraint(
          greaterThanOrEqualToConstant: Theme.Control.target)
        target.priority = .defaultHigh
        target.isActive = true
      }
      let stack = UIStackView(arrangedSubviews: views)
      stack.axis = .vertical
      stack.spacing = spacing
      stack.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(stack)
      let guide = contentView.layoutMarginsGuide
      NSLayoutConstraint.activate([
        stack.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
        stack.topAnchor.constraint(
          equalTo: contentView.topAnchor, constant: Theme.Spacing.extraSmall),
        stack.bottomAnchor.constraint(
          equalTo: contentView.bottomAnchor, constant: -Theme.Spacing.extraSmall),
      ])
    }

    fileprivate func updateFooter(_ environment: NativeViewContext) {
      let direction: UISemanticContentAttribute =
        environment.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      if semanticContentAttribute != direction { semanticContentAttribute = direction }
      let size = environment.dynamicTypeSize.category
      if traitCollection.preferredContentSizeCategory != size {
        traitOverrides.preferredContentSizeCategory = size
      }
      let color = Theme.accent.resolve(in: environment)
      if tintColor != color { tintColor = color }
    }
  }

  final class MobileSidebarPagingCell: UITableViewCell {
    private let search = TouchPrimaryActionButton(configuration: .plain())
    private let more = TouchPrimaryActionButton(configuration: .plain())
    private var commands = SidebarPagingCommands()
    private var displaying = false
    private var appeared = false
    private var lastRead: Int?
    private var pending: Task<Void, Never>?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      installFooter([search, more])
      search.contentHorizontalAlignment = .leading
      search.configuration?.image = UIImage(systemName: "magnifyingglass")
      search.configuration?.imagePadding = Theme.Spacing.small
      more.configuration?.baseForegroundColor = .secondaryLabel
      search.configuration?.titleLineBreakMode = .byWordWrapping
      more.configuration?.titleLineBreakMode = .byWordWrapping
      search.addAction(
        UIAction { [weak self] _ in
          guard let self, search.isEnabled else { return }
          commands.search?()
        }, for: .primaryActionTriggered)
      more.addAction(UIAction { [weak self] _ in self?.loadMore() }, for: .primaryActionTriggered)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ commands: SidebarPagingCommands, environment: NativeViewContext) {
      let previous = self.commands.nextPage
      let searchChanged = (self.commands.search == nil) != (commands.search == nil)
      self.commands = commands
      let page = commands.nextPage
      if previous?.scope != page?.scope || previous?.autoLoads !== page?.autoLoads {
        resetAppearance()
      } else if page?.shouldContinue(wasLoading: previous?.isLoading == true, lastRead: lastRead)
        == true
      {
        appeared = false
      }
      updateFooter(environment)
      search.isHidden = commands.search == nil
      search.isEnabled = environment.isEnabled && !search.isHidden
      search.accessibilityIdentifier = search.isHidden ? nil : "sidebar-search-all"
      let title = String(localized: "Search all sessions", locale: environment.locale)
      if search.configuration?.title != title { search.configuration?.title = title }
      more.isHidden = page == nil
      more.isEnabled = environment.isEnabled && page?.isLoading == false
      more.accessibilityIdentifier = more.isHidden ? nil : "sidebar-load-more"
      more.accessibilityLabel = page?.accessibilityLabel
      more.accessibilityValue = page?.accessibilityValue
      let loading = page?.isLoading == true
      let label = loading ? String(localized: "Loading…", locale: environment.locale) : page?.title
      if searchChanged || more.configuration?.title != label
        || more.configuration?.showsActivityIndicator != loading
      {
        var config = more.configuration
        config?.title = label
        config?.showsActivityIndicator = loading
        more.configuration = config
        invalidateIntrinsicContentSize()
      }
      scheduleRead()
    }

    func willDisplay() {
      displaying = true
      scheduleRead()
    }

    func didEndDisplaying() {
      displaying = false
      resetAppearance()
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window == nil { resetAppearance() } else { scheduleRead() }
    }

    // UIKit may configure this cell during prefetch or rebind it while a snapshot is being applied.
    private func scheduleRead() {
      guard displaying, window != nil, !appeared, let page = commands.nextPage else { return }
      appeared = true
      guard !page.isLoading, pending == nil else { return }
      pending = Task { @MainActor [weak self] in
        guard let self, !Task.isCancelled else { return }
        pending = nil
        guard displaying, window != nil, let current = commands.nextPage,
          current.takeAutomaticRead()
        else { return }
        lastRead = current.loaded
        current.load()
      }
    }

    private func loadMore() {
      guard more.isEnabled, let page = commands.nextPage, !page.isLoading else { return }
      pending?.cancel()
      pending = nil
      lastRead = page.loaded
      page.load()
    }

    private func resetAppearance() {
      pending?.cancel()
      pending = nil
      appeared = false
      lastRead = nil
    }

    override func prepareForReuse() {
      super.prepareForReuse()
      didEndDisplaying()
      commands = SidebarPagingCommands()
    }
  }

  final class MobileSidebarEmptyCell: UITableViewCell {
    private let placeholder = UIContentUnavailableView(configuration: .empty())
    private let message = UILabel()
    private let clear = TouchPrimaryActionButton(configuration: .plain())
    private var clearFilter: (@MainActor (SessionFilter?) -> Void)?
    private var displayed: SidebarEmptyState.Content?
    private var locale: Locale?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      installFooter([placeholder, message, clear], spacing: Theme.Spacing.small)
      message.font = .preferredFont(forTextStyle: .callout)
      message.adjustsFontForContentSizeCategory = true
      message.numberOfLines = 0
      message.textColor = .secondaryLabel
      clear.contentHorizontalAlignment = .leading
      clear.configuration?.contentInsets = .zero
      clear.configuration?.titleLineBreakMode = .byWordWrapping
      clear.configuration?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer
      {
        var attributes = $0
        attributes.font = .preferredFont(forTextStyle: .callout)
        return attributes
      }
      clear.addAction(
        UIAction { [weak self] _ in
          guard let self, clear.isEnabled else { return }
          clearFilter?(nil)
        }, for: .primaryActionTriggered)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(
      _ empty: SidebarEmptyState.Content,
      setQuickFilter: (@MainActor (SessionFilter?) -> Void)?,
      environment: NativeViewContext
    ) {
      updateFooter(environment)
      let offered = clearFilter != nil
      clearFilter = if case .filteredOut = empty { setQuickFilter } else { nil }
      clear.isEnabled = environment.isEnabled && clearFilter != nil
      guard displayed != empty || locale != environment.locale || offered != (clearFilter != nil)
      else { return }
      displayed = empty
      locale = environment.locale
      var configuration: UIContentUnavailableConfiguration?
      message.text = nil
      switch empty {
      case .loading:
        configuration = .loading()
        configuration?.text = String(localized: "Loading sessions…", locale: environment.locale)
      case .noMatches(let query):
        configuration = .search()
        configuration?.text = String(
          localized: "No Results for “\(query)”", locale: environment.locale)
      case .empty(let title):
        configuration = .empty()
        configuration?.text = title
        configuration?.image = UIImage(systemName: "bubble.left.and.bubble.right")
      case .filteredOut(let title):
        message.text = title
        clear.configuration?.title = String(
          localized: "Show All Sessions", locale: environment.locale)
      case .nothing: break
      }
      placeholder.configuration = configuration ?? UIContentUnavailableConfiguration.empty()
      placeholder.isHidden = configuration == nil
      message.isHidden = message.text == nil
      clear.isHidden = clearFilter == nil
      clear.accessibilityIdentifier = clear.isHidden ? nil : "sidebar-clear-filter"
      invalidateIntrinsicContentSize()
    }

    override func prepareForReuse() {
      super.prepareForReuse()
      clearFilter = nil
      displayed = nil
    }
  }
#endif
