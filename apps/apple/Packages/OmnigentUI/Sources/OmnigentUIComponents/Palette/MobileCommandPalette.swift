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
#endif
