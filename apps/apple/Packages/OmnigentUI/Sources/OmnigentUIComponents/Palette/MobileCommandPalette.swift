#if os(iOS)
  import OmnigentPlatform
  import UIKit

  extension PaletteSurface: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = MobileCommandPalette
    func makeControl(context: Context) -> MobileCommandPalette {
      MobileCommandPalette(surface: self)
    }

    func refresh(_ controller: MobileCommandPalette, context: Context) {
      controller.update(self, environment: context.environment)
    }
  }

  /// The search field stays in its window while the scope, page and results change.
  final class MobileCommandPalette: UIViewController {
    private var surface: PaletteSurface
    private let search: UISearchTextField
    private let coordinator: SearchField.Coordinator
    private let results = MobilePaletteController(style: .plain)
    private let back = TouchPrimaryActionButton(type: .system)
    private let close = TouchPrimaryActionButton(type: .system)
    private let scope = UISegmentedControl(items: PaletteScope.allCases.map(\.rawValue))
    private let context = UILabel()
    private let unavailable = UILabel()
    private let help = UILabel()
    private let shortcut = UILabel()
    private let actions = TouchPrimaryActionButton(type: .system)
    private let scopeLine = UIStackView()
    private let footer = UIStackView()
    private let resultArea = UIView()
    private var placeholder: UIContentUnavailableView?

    init(surface: PaletteSurface) {
      self.surface = surface
      coordinator = surface.searchField.makeCoordinator()
      search = surface.searchField.makeTextField(delegate: coordinator)
      super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var keyCommands: [UIKeyCommand] {
      var keys: [AppShortcut] = [
        .init(.upArrow, modifiers: []), .init(.downArrow, modifiers: []),
        .init(.escape, modifiers: []),
      ]
      if surface.showActions != nil {
        keys += [.init(.return), .init(.return, modifiers: .control)]
      }
      if surface.switchRecent != nil {
        keys += [.init("[", modifiers: .control), .init("]", modifiers: .control)]
      }
      return keys.map { shortcut in
        let command = UIKeyCommand(
          input: shortcut.key.input, modifierFlags: shortcut.modifiers,
          action: #selector(pressed(_:)))
        command.wantsPriorityOverSystemBehavior = true
        return command
      }
    }

    @objc private func pressed(_ key: UIKeyCommand) {
      if let input = key.input { _ = surface.handle(input, modifiers: key.modifierFlags) }
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      view.backgroundColor = .clear
      view.accessibilityIdentifier = "command-palette"
      configureControls()
      installLayout()
      adaptBars()
      registerForTraitChanges(
        [UITraitPreferredContentSizeCategory.self], action: #selector(adaptBars))
    }

    private func configureControls() {
      back.setImage(UIImage(systemName: "chevron.backward"), for: .normal)
      close.setImage(UIImage(systemName: "xmark"), for: .normal)
      back.accessibilityIdentifier = "palette-back"
      close.accessibilityIdentifier = "palette-close"
      actions.accessibilityIdentifier = "palette-show-actions"
      scope.accessibilityIdentifier = "palette-scope"
      back.addAction(
        UIAction { [weak self] _ in self?.surface.back?() }, for: .primaryActionTriggered)
      close.addAction(
        UIAction { [weak self] _ in self?.surface.dismiss() }, for: .primaryActionTriggered)
      actions.addAction(
        UIAction { [weak self] _ in self?.surface.showActions?() }, for: .primaryActionTriggered)
      scope.addTarget(self, action: #selector(changeScope), for: .valueChanged)
      for button in [back, close, actions] {
        button.isPointerInteractionEnabled = true
        let width = button.widthAnchor.constraint(
          greaterThanOrEqualToConstant: Theme.Control.target)
        width.priority = .defaultHigh
        width.isActive = true
      }
      for label in [context, unavailable, help, shortcut] {
        label.font = .preferredFont(forTextStyle: .caption1)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
      }
      context.textAlignment = .natural
      context.lineBreakMode = .byTruncatingTail
      context.numberOfLines = 1
      actions.titleLabel?.font = .preferredFont(forTextStyle: .caption1)
      actions.titleLabel?.adjustsFontForContentSizeCategory = true
      actions.setContentCompressionResistancePriority(.required, for: .horizontal)
      scope.setContentCompressionResistancePriority(.required, for: .horizontal)
      for control in [scope as UIControl, actions] {
        let height = control.heightAnchor.constraint(
          greaterThanOrEqualToConstant: Theme.Control.target)
        height.priority = .defaultHigh
        height.isActive = true
      }
      shortcut.setContentHuggingPriority(.required, for: .horizontal)
    }

    private func installLayout() {
      let header = UIStackView(arrangedSubviews: [back, search, close])
      header.spacing = Theme.Spacing.small
      header.alignment = .fill
      header.isLayoutMarginsRelativeArrangement = true
      header.directionalLayoutMargins = .init(
        top: Theme.Spacing.small, leading: Theme.Spacing.large,
        bottom: Theme.Spacing.small, trailing: Theme.Spacing.large)
      configure(scopeLine, views: [scope, unavailable, context], inset: Theme.Spacing.large)
      configure(footer, views: [help, actions, shortcut], inset: Theme.Spacing.medium)
      addChild(results)
      let list: UIView = results.view
      list.translatesAutoresizingMaskIntoConstraints = false
      resultArea.addSubview(list)
      let content = UIStackView(arrangedSubviews: [
        header, scopeLine, rule(), resultArea, rule(), footer,
      ])
      content.axis = .vertical
      content.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(content)
      let safe = view.safeAreaLayoutGuide
      let bottom = content.bottomAnchor.constraint(equalTo: safe.bottomAnchor)
      bottom.priority = .defaultHigh
      NSLayoutConstraint.activate([
        list.topAnchor.constraint(equalTo: resultArea.topAnchor),
        list.bottomAnchor.constraint(equalTo: resultArea.bottomAnchor),
        list.leadingAnchor.constraint(equalTo: resultArea.leadingAnchor),
        list.trailingAnchor.constraint(equalTo: resultArea.trailingAnchor),
        search.heightAnchor.constraint(greaterThanOrEqualToConstant: Theme.Control.target),
        content.topAnchor.constraint(equalTo: safe.topAnchor),
        content.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
        content.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
        content.bottomAnchor.constraint(lessThanOrEqualTo: safe.bottomAnchor),
        content.bottomAnchor.constraint(lessThanOrEqualTo: view.keyboardLayoutGuide.topAnchor),
        bottom,
      ])
      results.didMove(toParent: self)
    }

    private func configure(_ stack: UIStackView, views: [UIView], inset: CGFloat) {
      for view in views { stack.addArrangedSubview(view) }
      stack.spacing = Theme.Spacing.small
      stack.isLayoutMarginsRelativeArrangement = true
      stack.directionalLayoutMargins = .init(
        top: Theme.Spacing.extraSmall, leading: inset,
        bottom: Theme.Spacing.extraSmall, trailing: inset)
      stack.setContentHuggingPriority(.required, for: .vertical)
    }

    @objc private func adaptBars() {
      let large = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
      for stack in [scopeLine, footer] {
        stack.axis = large ? .vertical : .horizontal
        stack.alignment = large ? .leading : .center
      }
    }

    private func rule() -> UIView {
      let line = UIView()
      line.backgroundColor = .separator
      line.heightAnchor.constraint(equalToConstant: 1 / traitCollection.displayScale).isActive =
        true
      return line
    }

    @objc private func changeScope() {
      let index = scope.selectedSegmentIndex
      if PaletteScope.allCases.indices.contains(index) {
        surface.changeScope(PaletteScope.allCases[index])
      }
    }

    func update(_ next: PaletteSurface, environment: NativeViewContext) {
      let previousEmpty = surface.empty
      surface = next
      loadViewIfNeeded()
      next.searchField.update(search, coordinator: coordinator, enabled: environment.isEnabled)
      back.accessibilityLabel = String(localized: "Back", locale: next.locale)
      close.accessibilityLabel = String(localized: "Close", locale: next.locale)
      scope.accessibilityLabel = String(localized: "Search scope", locale: next.locale)
      back.isHidden = next.back == nil
      scope.isHidden = next.scope == nil
      scope.selectedSegmentIndex =
        next.scope.flatMap { PaletteScope.allCases.firstIndex(of: $0) }
        ?? UISegmentedControl.noSegment
      context.text = next.contextTitle
      unavailable.text = next.unavailableAction
      unavailable.isHidden = next.unavailableAction == nil
      help.text = next.keyHelp
      shortcut.text = next.shortcut
      shortcut.isHidden = next.showActions != nil
      actions.setTitle(next.actionsTitle, for: .normal)
      actions.isHidden = next.showActions == nil
      results.update(next.list, color: ThemeColor.selection.resolve(in: environment))
      if previousEmpty != next.empty || (next.empty != nil && placeholder == nil) {
        showEmpty(next.empty)
      }
    }

    private func showEmpty(_ empty: PaletteEmptyState?) {
      guard let empty else {
        placeholder?.removeFromSuperview()
        placeholder = nil
        return
      }
      var configuration = UIContentUnavailableConfiguration.empty()
      configuration.text = empty.title
      configuration.secondaryText = empty.detail
      configuration.image = UIImage(systemName: empty.symbol)
      if let placeholder {
        placeholder.configuration = configuration
      } else {
        let placeholder = UIContentUnavailableView(configuration: configuration)
        placeholder.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        placeholder.frame = resultArea.bounds
        resultArea.addSubview(placeholder)
        self.placeholder = placeholder
      }
    }
  }

  // MARK: - MobilePaletteCell

  final class MobilePaletteCell: UITableViewCell {
    private let title = UILabel()
    private let detail = UILabel()
    private let breadcrumb = UILabel()
    private let shortcut = UILabel()
    private let symbol = UIImageView()
    private var entry: PaletteEntry?
    private var styledText: (title: AttributedString, detail: AttributedString)?
    private var activate: (() -> Bool)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      isAccessibilityElement = true
      selectionStyle = .none
      title.numberOfLines = 0
      detail.numberOfLines = 2
      detail.textColor = .secondaryLabel
      breadcrumb.textColor = .secondaryLabel
      shortcut.textColor = .secondaryLabel
      symbol.contentMode = .scaleAspectFit
      symbol.tintColor = .label
      symbol.adjustsImageSizeForAccessibilityContentSizeCategory = true
      let labels = UIStackView(arrangedSubviews: [title, breadcrumb, detail])
      labels.axis = .vertical
      labels.spacing = Theme.Spacing.tiny
      let line = UIStackView(arrangedSubviews: [symbol, labels, shortcut])
      line.alignment = .center
      line.spacing = Theme.Spacing.medium
      shortcut.setContentHuggingPriority(.required, for: .horizontal)
      shortcut.setContentCompressionResistancePriority(.required, for: .horizontal)
      line.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(line)
      let margins = contentView.layoutMarginsGuide
      NSLayoutConstraint.activate([
        contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: Theme.Control.target),
        symbol.widthAnchor.constraint(equalToConstant: 24),
        line.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
        line.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
        line.topAnchor.constraint(equalTo: contentView.topAnchor, constant: Theme.Spacing.small),
        line.bottomAnchor.constraint(
          equalTo: contentView.bottomAnchor, constant: -Theme.Spacing.small),
      ])
      registerForTraitChanges(
        [UITraitPreferredContentSizeCategory.self, UITraitLegibilityWeight.self],
        action: #selector(applyText))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(
      _ entry: PaletteEntry, highlighted: (title: AttributedString, detail: AttributedString),
      activate: @escaping () -> Bool
    ) {
      self.activate = activate
      self.entry = entry
      self.styledText = highlighted
      symbol.image = UIImage(
        systemName: entry.symbol,
        withConfiguration: UIImage.SymbolConfiguration(textStyle: .callout))
      shortcut.text = entry.shortcut
      shortcut.isHidden = entry.shortcut.isEmpty
      breadcrumb.isHidden = entry.breadcrumb == nil
      contentView.alpha = entry.isEnabled ? 1 : 0.45
      accessibilityIdentifier = "palette-result-\(entry.id)"
      accessibilityLabel = entry.accessibilityLabel
      accessibilityTraits = entry.isEnabled ? [.button] : [.button, .notEnabled]
      applyText()
    }

    func mark(_ selected: Bool, color: UIColor) {
      backgroundColor = selected ? color : .clear
      if selected {
        accessibilityTraits.insert(.selected)
      } else {
        accessibilityTraits.remove(.selected)
      }
    }

    override func accessibilityActivate() -> Bool { activate?() ?? false }

    @objc private func applyText() {
      guard let highlighted = styledText, let entry else { return }
      let label = UIFont.preferredFont(forTextStyle: .callout, compatibleWith: traitCollection)
      let caption = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection)
      title.attributedText = PaletteEntry.styled(
        highlighted.title, size: label.pointSize, weight: .medium)
      detail.attributedText = PaletteEntry.styled(
        highlighted.detail, size: caption.pointSize, weight: .regular)
      shortcut.font = .monospacedSystemFont(ofSize: caption.pointSize, weight: .regular)
      if let crumb = entry.breadcrumb {
        breadcrumb.attributedText = crumb.attributedCaption(font: caption)
      }
    }

  }

  // MARK: - MobilePaletteStatusCell

  final class MobilePaletteStatusCell: UITableViewCell {
    private let progress = UIActivityIndicatorView(style: .medium)
    private let warning = UIImageView(image: UIImage(systemName: "exclamationmark.triangle"))
    private let message = UILabel()
    private let detail = UILabel()
    private let button = TouchPrimaryActionButton(type: .system)
    private let labels = UIStackView()
    private var trailing: NSLayoutConstraint?
    private var content: PaletteSearchStatus.Content?
    private var action: (() -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      selectionStyle = .none
      backgroundColor = .clear
      isAccessibilityElement = false
      progress.isAccessibilityElement = false
      warning.isAccessibilityElement = false
      warning.tintColor = .secondaryLabel
      warning.contentMode = .scaleAspectFit
      warning.preferredSymbolConfiguration = .init(textStyle: .callout)
      warning.adjustsImageSizeForAccessibilityContentSizeCategory = true
      message.font = .preferredFont(forTextStyle: .callout)
      message.numberOfLines = 0
      detail.font = .preferredFont(forTextStyle: .caption1)
      detail.numberOfLines = 2
      labels.axis = .vertical
      labels.alignment = .leading
      labels.spacing = Theme.Spacing.tiny
      for label in [message, detail] {
        label.textColor = .secondaryLabel
        label.adjustsFontForContentSizeCategory = true
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        labels.addArrangedSubview(label)
      }
      button.titleLabel?.font = .preferredFont(forTextStyle: .callout)
      button.titleLabel?.adjustsFontForContentSizeCategory = true
      button.setContentHuggingPriority(.required, for: .horizontal)
      button.setContentCompressionResistancePriority(.required, for: .horizontal)
      button.addTarget(self, action: #selector(activate), for: .primaryActionTriggered)
      let line = UIStackView(arrangedSubviews: [progress, warning, labels, button])
      line.spacing = Theme.Spacing.small
      line.alignment = .center
      line.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(line)
      let margins = contentView.layoutMarginsGuide
      trailing = line.trailingAnchor.constraint(equalTo: margins.trailingAnchor)
      NSLayoutConstraint.activate([
        line.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
        line.trailingAnchor.constraint(lessThanOrEqualTo: margins.trailingAnchor),
        line.topAnchor.constraint(equalTo: margins.topAnchor, constant: Theme.Spacing.small),
        line.bottomAnchor.constraint(equalTo: margins.bottomAnchor, constant: -Theme.Spacing.small),
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ status: PaletteSearchStatus) {
      action = status.action
      let next = status.content
      guard content != next else { return }
      content = next
      message.accessibilityIdentifier = next == .searching ? "palette-searching" : nil
      message.text = next.message
      labels.isHidden = next.message == nil
      warning.isHidden = next.failure == nil
      detail.isHidden = next.failure == nil
      detail.text = next.failure
      trailing?.isActive = next.failure != nil
      button.isHidden = next.button == nil
      button.setTitle(next.button?.title, for: .normal)
      button.accessibilityIdentifier = next.button?.identifier
      updateProgress()
      invalidateIntrinsicContentSize()
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      updateProgress()
    }

    private func updateProgress() {
      if content == .searching, window != nil {
        progress.startAnimating()
      } else {
        progress.stopAnimating()
      }
    }

    @objc private func activate() { action?() }
  }

  // MARK: - MobileRecentSessionsPanel

  /// The same recent-session selection as the desktop switcher, with a touch-sized list.
  final class MobileRecentSessionsPanel: UIView, NativeMeasuring {
    private let list = RecentSessionsListView()
    private let heading = UILabel()
    private let help = UILabel()
    private var source: RecentSessionsSwitcherView

    init(_ source: RecentSessionsSwitcherView) {
      self.source = source
      super.init(frame: .zero)
      accessibilityIdentifier = "recent-sessions-switcher"
      layer.shadowOpacity = 0.2
      layer.shadowRadius = 20
      layer.shadowOffset = CGSize(width: 0, height: 8)
      let background = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
      background.layer.cornerRadius = 12
      background.clipsToBounds = true
      background.layer.borderWidth = 1
      background.layer.borderColor = UIColor.separator.cgColor
      addSubview(background)
      heading.text = String(localized: RecentSessionsSwitcherView.heading)
      heading.font = .preferredFont(forTextStyle: .headline)
      heading.accessibilityTraits.insert(.header)
      help.text = String(localized: RecentSessionsSwitcherView.help)
      help.font = .preferredFont(forTextStyle: .caption1)
      help.textColor = .secondaryLabel
      for label in [heading, help] {
        label.numberOfLines = 0
        label.adjustsFontForContentSizeCategory = true
      }
      let stack = UIStackView(arrangedSubviews: [heading, list, help])
      stack.axis = .vertical
      stack.spacing = Theme.Spacing.small
      background.contentView.addSubview(stack)
      background.translatesAutoresizingMaskIntoConstraints = false
      stack.translatesAutoresizingMaskIntoConstraints = false
      let inset = Theme.Spacing.medium
      NSLayoutConstraint.activate([
        background.leadingAnchor.constraint(equalTo: leadingAnchor),
        background.trailingAnchor.constraint(equalTo: trailingAnchor),
        background.topAnchor.constraint(equalTo: topAnchor),
        background.bottomAnchor.constraint(equalTo: bottomAnchor),
        stack.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: inset),
        stack.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -inset),
        stack.topAnchor.constraint(equalTo: background.topAnchor, constant: inset),
        stack.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -inset),
      ])
      display(source)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      let width = min(480, limit.width ?? 480)
      let label = CGSize(
        width: max(1, width - 2 * Theme.Spacing.medium), height: .greatestFiniteMagnitude)
      let labels = heading.sizeThatFits(label).height + help.sizeThatFits(label).height
      let height =
        labels + 2 * (Theme.Spacing.medium + Theme.Spacing.small)
        + min(250, CGFloat(source.state.rows.count) * 44)
      return CGSize(width: width, height: min(limit.height ?? height, height))
    }

    override var intrinsicContentSize: CGSize {
      preferredSize(in: .init(width: bounds.width > 0 ? bounds.width : nil))
    }

    func display(_ next: RecentSessionsSwitcherView) {
      let countChanged = source.state.rows.count != next.state.rows.count
      source = next
      list.update(next)
      if countChanged { invalidateIntrinsicContentSize() }
    }
  }
#endif
