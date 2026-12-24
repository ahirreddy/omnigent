#if os(iOS)
  import OmnigentCoreFFI
  import OmnigentPlatform
  import UIKit

  struct MobilePaneLayoutEditor: NativeControlConfiguration {
    let source: PaneArrangerButton
    let dismiss: () -> Void
    let close: ((String) -> Void)?

    typealias Coordinator = Void
    typealias Control = MobilePaneEditorController
    func makeControl(context: Context) -> MobilePaneEditorController {
      MobilePaneEditorController()
    }

    func refresh(_ controller: MobilePaneEditorController, context: Context) {
      controller.show(self, in: context.environment)
    }
  }

  final class MobilePaneEditorController: UIViewController {
    private let content = MobilePaneEditorContent(frame: .zero)
    private var editor: MobilePaneLayoutEditor?
    private var environment = NativeViewContext()
    private var moveSource: String?
    private var placement: TabPaneEdge?
    private var partner: String?
    private var labelsLocale: Locale?
    private let done = TouchPrimaryActionButton(type: .system)
    private let move = TouchPrimaryActionButton(type: .system)
    private let hide = TouchPrimaryActionButton(type: .system)
    private let close = TouchPrimaryActionButton(type: .system)
    private lazy var cancel = TouchPrimaryActionButton(type: .system)
    private lazy var destination = MobilePanePartnerMenu.MenuButton(type: .system)
    private let right = TouchPrimaryActionButton(type: .system)
    private let down = TouchPrimaryActionButton(type: .system)
    private var presets: [PaneArrangement: UIButton] = [:]

    override func loadView() {
      view = content
      install(done, in: content.header, identifier: "arrange-done") { $0.editor?.dismiss() }
      install(move, in: content.operations, identifier: "arrange-move") { $0.beginMove() }
      install(hide, in: content.operations, identifier: "arrange-hide") { owner in
        if let pane = owner.editor?.source { pane.hide?(pane.focused) }
      }
      install(close, in: content.operations, identifier: "arrange-close-pane") { owner in
        if let editor = owner.editor { editor.close?(editor.source.focused) }
      }
      content.partner.shortcutOwner = self
      install(right, in: content.splitActions, identifier: "arrange-split-right") { $0.add(.right) }
      install(down, in: content.splitActions, identifier: "arrange-split-down") { $0.add(.below) }
    }

    private func addPresets(for count: Int) {
      guard count > 1 else { return }
      for preset in PaneArrangement.allCases
      where presets[preset] == nil && (preset != .grid || count > 2) {
        let button = TouchPrimaryActionButton(type: .system)
        presets[preset] = button
        install(button, in: content.presets, identifier: "arrange-preset-\(preset.rawValue)") {
          $0.applyPreset(preset)
        }
        label(preset, on: button)
      }
    }

    private func installMoveOptions() {
      guard content.moving.arrangedSubviews.isEmpty else { return }
      install(destination, in: content.moving, identifier: "arrange-placement")
      destination.showsMenuAsPrimaryAction = true
      destination.shortcutOwner = self
      content.moving.addArrangedSubview(content.instruction)
      install(cancel, in: content.moving, identifier: "arrange-cancel-move") { $0.endMove() }
    }

    private func install(
      _ button: UIButton, in stack: UIStackView, identifier: String,
      action: ((MobilePaneEditorController) -> Void)? = nil
    ) {
      var configuration = UIButton.Configuration.plain()
      configuration.background.backgroundColor = .tertiarySystemFill
      configuration.background.cornerRadius = 8
      configuration.imagePadding = 6
      configuration.titleLineBreakMode = .byWordWrapping
      button.configuration = configuration
      button.accessibilityIdentifier = identifier
      button.accessibilityElements = []
      button.isPointerInteractionEnabled = true
      let height = button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
      height.priority = .defaultHigh
      height.isActive = true
      if let action {
        button.addAction(
          UIAction { [weak self] _ in if let self { action(self) } },
          for: .primaryActionTriggered)
      }
      stack.addArrangedSubview(button)
    }

    func show(_ next: MobilePaneLayoutEditor, in environment: NativeViewContext) {
      loadViewIfNeeded()
      editor = next
      self.environment = environment
      content.semanticContentAttribute =
        environment.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      content.isUserInteractionEnabled = environment.isEnabled
      if let moveSource, !next.source.layout.keys.contains(moveSource) { self.moveSource = nil }
      if let partner, !next.source.available.contains(where: { $0.id == partner }) {
        self.partner = nil
      }
      if labelsLocale != environment.locale {
        labelsLocale = environment.locale
        localizedControls()
      }
      refresh()
    }

    private func text(_ resource: LocalizedStringResource) -> String {
      var resource = resource
      resource.locale = environment.locale
      return String(localized: resource)
    }

    private func localizedControls() {
      content.heading.text = text("Arrange Panes")
      done.configuration?.title = text("Done")
      move.configuration?.title = text("Move or Swap…")
      hide.configuration?.title = text("Hide Pane")
      hide.accessibilityHint = text("Keep this tab open in the tab strip")
      right.configuration?.title = text("Split Right")
      right.configuration?.image = UIImage(systemName: "rectangle.split.2x1")
      down.configuration?.title = text("Split Down")
      down.configuration?.image = UIImage(systemName: "rectangle.split.1x2")
      for (preset, button) in presets { label(preset, on: button) }
      content.updateControlWidths()
    }

    private func label(_ preset: PaneArrangement, on button: UIButton) {
      var configuration = button.configuration
      configuration?.title = text(LocalizedStringResource(stringLiteral: preset.rawValue))
      configuration?.image = UIImage(systemName: preset.symbol)
      button.configuration = configuration
    }

    private func refresh() {
      guard let editor else { return }
      let source = editor.source
      let count = source.layout.keys.count
      let moving = moveSource != nil
      content.map.show(
        .init(
          layout: source.layout, focused: moveSource ?? source.focused, title: source.title,
          select: { [weak self] in self?.choose($0) },
          move: { [weak self] in self?.applyMove($0, to: $1, edge: $2) }),
        in: environment)
      addPresets(for: count)
      setHidden(content.presets, count < 2)
      if let grid = presets[.grid] { setHidden(grid, count < 3) }
      setHidden(content.moving, !moving)
      setHidden(content.selection, moving)
      setHidden(move, count < 2)
      setHidden(hide, count < 2 || source.hide == nil)
      setHidden(close, editor.close == nil)
      setHidden(content.operations, content.operations.arrangedSubviews.allSatisfy(\.isHidden))
      setHidden(content.splitting, moving || source.split == nil)
      setHidden(content.partnerRow, source.available.isEmpty || source.insert == nil)
      let title = source.title(source.focused)
      if content.selected.text != title { content.selected.text = title }
      close.accessibilityHint = title
      let closeLabel = text(source.closeTitle)
      if close.configuration?.title != closeLabel {
        close.configuration?.title = closeLabel
        content.updateControlWidths()
      }
      if let moveSource { setupPlacement(source.title(moveSource)) }
      content.updateAccessibilityOrder()
      if !content.splitting.isHidden && !content.partnerRow.isHidden { updatePartner(source) }
    }

    private func setHidden(_ view: UIView, _ hidden: Bool) {
      guard view.isHidden != hidden else { return }
      view.accessibilityElementsHidden = hidden
      view.isHidden = hidden
      content.updateControlWidths()
    }

    private func updatePartner(_ source: PaneArrangerButton) {
      let selection = NativeValue<String?>(
        get: { [weak self] in self?.partner },
        set: { [weak self] id in
          self?.partner = id
          if let self, let source = editor?.source { updatePartner(source) }
        })
      content.partner.show(
        .init(available: source.available, selection: selection), environment: environment)
    }

    private func applyPreset(_ preset: PaneArrangement) {
      guard let source = editor?.source else { return }
      moveSource = nil
      source.apply(source.layout.arranged(preset), source.focused)
      refresh()
    }

    private func beginMove() {
      placement = nil
      moveSource = editor?.source.focused
      refresh()
      unsafe UIAccessibility.post(notification: .layoutChanged, argument: destination)
    }

    private func endMove() {
      moveSource = nil
      refresh()
      unsafe UIAccessibility.post(notification: .layoutChanged, argument: move)
    }

    private func setupPlacement(_ title: String) {
      installMoveOptions()
      cancel.configuration?.title = text("Cancel Move")
      content.instruction.text = text("Choose a destination pane in the layout.")
      let label = text("Move \(title)")
      let choices: [TabPaneEdge?] = [nil] + TabPaneEdge.allCases.map(Optional.some)
      let actions = choices.map { edge in
        let name =
          edge.map { text(LocalizedStringResource(stringLiteral: $0.label)) }
          ?? text("Swap positions")
        return UIAction(title: name, state: edge == placement ? .on : .off) { [weak self] _ in
          self?.placement = edge
          self?.refresh()
        }
      }
      let value = actions.first { $0.state == .on }?.title ?? ""
      destination.configuration?.title = "\(label): \(value)"
      destination.accessibilityLabel = label
      destination.accessibilityValue = value
      destination.menu = UIMenu(options: .singleSelection, children: actions)
    }

    private func choose(_ id: String) {
      if let moveSource {
        if moveSource != id { applyMove(moveSource, to: id, edge: placement) }
      } else {
        editor?.source.select(id)
      }
    }

    private func applyMove(_ id: String, to target: String, edge: TabPaneEdge?) {
      guard let source = editor?.source else { return }
      moveSource = nil
      source.apply(source.layout.moving(id, to: target, edge: edge), id)
      refresh()
    }

    private func add(_ edge: TabPaneEdge) {
      guard let source = editor?.source, let split = source.split else { return }
      let selected = partner
      partner = nil
      if let selected, source.available.contains(where: { $0.id == selected }),
        let insert = source.insert
      {
        insert(selected, source.focused, edge)
      } else {
        split(source.focused, edge.axis)
      }
      refresh()
    }

    override var canBecomeFirstResponder: Bool { true }

    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      becomeFirstResponder()
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      for input in [UIKeyCommand.inputEscape, "\r"] {
        addKeyCommand(
          UIKeyCommand(input: input, modifierFlags: [], action: #selector(dismissFromKey(_:))))
      }
    }

    @objc private func dismissFromKey(_ command: UIKeyCommand) { editor?.dismiss() }

    override func accessibilityPerformEscape() -> Bool {
      editor?.dismiss()
      return true
    }
  }

  // MARK: - MobilePaneEditorContent

  /// Keeps pane controls reachable in short windows and with accessibility text sizes.
  final class MobilePaneEditorContent: UIView {
    let scroll = UIScrollView()
    let map = PanePreviewView(frame: .zero)
    let partner = MobilePanePartnerMenu.makeButton()
    let partnerRow = UIStackView()
    let heading = UILabel()
    let selected = UILabel()
    let instruction = UILabel()
    let presets = UIStackView()
    let selection = UIStackView()
    let operations = UIStackView()
    let moving = UIStackView()
    let splitting = UIStackView()
    let splitActions = UIStackView()
    let header = UIStackView()
    private let stack = UIStackView()
    private var accessibilityOrderChanged = true
    private var measuredWidth: CGFloat?
    private var category: UIContentSizeCategory?

    override init(frame: CGRect) {
      super.init(frame: frame)
      backgroundColor = .systemBackground
      heading.font = UIFontMetrics(forTextStyle: .title2).scaledFont(
        for: .systemFont(ofSize: 22, weight: .bold))
      heading.accessibilityTraits.insert(.header)
      selected.font = .preferredFont(forTextStyle: .headline)
      selected.accessibilityTraits.insert(.header)
      instruction.font = .preferredFont(forTextStyle: .callout)
      for label in [heading, selected, instruction] {
        label.numberOfLines = 0
        label.adjustsFontForContentSizeCategory = true
      }
      assemble()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func assemble() {
      scroll.alwaysBounceVertical = false
      scroll.accessibilityIdentifier = "arrange-scroll"
      addSubview(scroll)
      scroll.addSubview(stack)
      for view in [scroll, stack] { view.translatesAutoresizingMaskIntoConstraints = false }
      for group in [stack, selection, splitting, moving] {
        group.axis = .vertical
        group.spacing = 8
      }
      stack.spacing = 14
      for row in [header, operations, presets, splitActions] {
        row.spacing = 8
        row.alignment = .fill
        row.distribution = .fill
      }
      header.addArrangedSubview(heading)
      selection.addArrangedSubview(selected)
      selection.addArrangedSubview(operations)
      let targetHeight = partner.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
      targetHeight.priority = .defaultHigh
      targetHeight.isActive = true
      let spacer = UIView()
      spacer.isAccessibilityElement = false
      partner.setContentHuggingPriority(.required, for: .horizontal)
      partnerRow.addArrangedSubview(partner)
      partnerRow.addArrangedSubview(spacer)
      splitting.addArrangedSubview(partnerRow)
      splitting.addArrangedSubview(splitActions)
      for item in [header, presets, map, moving, selection, splitting] {
        stack.addArrangedSubview(item)
      }
      let content = scroll.contentLayoutGuide
      let frame = scroll.frameLayoutGuide
      let fill = stack.heightAnchor.constraint(
        greaterThanOrEqualTo: frame.heightAnchor, constant: -40)
      fill.priority = .defaultHigh
      let mapHeight = map.heightAnchor.constraint(equalToConstant: 156)
      mapHeight.priority = UILayoutPriority(45)
      NSLayoutConstraint.activate([
        scroll.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
        scroll.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor),
        scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
        scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
        stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
        stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
        stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
        stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
        stack.widthAnchor.constraint(equalTo: frame.widthAnchor, constant: -40),
        map.heightAnchor.constraint(greaterThanOrEqualToConstant: 110), mapHeight, fill,
      ])
    }

    func updateAccessibilityOrder() {
      guard accessibilityOrderChanged else { return }
      accessibilityOrderChanged = false
      var elements: [UIView] = header.arrangedSubviews
      if !presets.isHidden { elements += presets.arrangedSubviews.filter { !$0.isHidden } }
      elements.append(map)
      if !moving.isHidden { elements += moving.arrangedSubviews }
      if !selection.isHidden {
        elements.append(selected)
        elements += operations.arrangedSubviews.filter { !$0.isHidden }
      }
      if !splitting.isHidden {
        if !partnerRow.isHidden { elements.append(partner) }
        elements += splitActions.arrangedSubviews
      }
      stack.accessibilityElements = elements
    }

    func updateControlWidths() {
      accessibilityOrderChanged = true
      measuredWidth = nil
      setNeedsLayout()
    }

    override func layoutSubviews() {
      let width = max(0, bounds.width - 40)
      let size = traitCollection.preferredContentSizeCategory
      if width > 0 && (width != measuredWidth || size != category) {
        measuredWidth = width
        category = size
        for row in [header, operations, presets, splitActions] {
          let shown = row.arrangedSubviews.filter { !$0.isHidden }
          let needed =
            shown.reduce(CGFloat.zero) { $0 + $1.intrinsicContentSize.width }
            + CGFloat(max(0, shown.count - 1)) * row.spacing
          row.axis = size.isAccessibilityCategory || needed > width ? .vertical : .horizontal
        }
      }
      super.layoutSubviews()
    }
  }

  // MARK: - MobilePanePartnerMenu

  /// The tab to place in the next split. Build the full list only when the menu opens.
  struct MobilePanePartnerMenu: NativeControlConfiguration {
    let available: [TabItemState]
    @NativeValue var selection: String?

    typealias Coordinator = Void
    typealias Control = Button
    func makeControl(context: Context) -> Button { Self.makeButton() }

    static func makeButton() -> Button {
      let button = Button(type: .system)
      var configuration = UIButton.Configuration.bordered()
      configuration.image = UIImage(systemName: "chevron.up.chevron.down")
      configuration.preferredSymbolConfigurationForImage = .init(scale: .small)
      configuration.imagePlacement = .trailing
      configuration.imagePadding = Theme.Spacing.small
      configuration.titleLineBreakMode = .byTruncatingTail
      button.configuration = configuration
      button.showsMenuAsPrimaryAction = true
      button.isPointerInteractionEnabled = true
      button.accessibilityIdentifier = "arrange-split-partner"
      button.menu = UIMenu(
        options: .singleSelection,
        children: [
          UIDeferredMenuElement.uncached { [weak button] complete in
            complete(button?.choices() ?? [])
          }
        ])
      return button
    }

    func refresh(_ button: Button, context: Context) {
      button.show(self, environment: context.environment)
    }

    func measure(_ proposal: ControlSizeLimit, control uiView: Button, context: Context) -> CGSize?
    {
      let width = max(0, min(uiView.intrinsicContentSize.width, proposal.width ?? .infinity))
      return CGSize(width: width, height: max(44, uiView.intrinsicContentSize.height))
    }

    class MenuButton: UIButton {
      // Let menu type selection own the keyboard while the menu is onscreen.
      weak var shortcutOwner: UIViewController?
      private var resumesShortcuts = false

      override func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
      ) -> UIContextMenuConfiguration? {
        let configuration = super.contextMenuInteraction(
          interaction, configurationForMenuAtLocation: location)
        if configuration != nil, let shortcutOwner, shortcutOwner.isFirstResponder {
          resumesShortcuts = shortcutOwner.resignFirstResponder()
        }
        return configuration
      }

      override func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        willEndFor configuration: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?
      ) {
        super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
        guard resumesShortcuts else { return }
        resumesShortcuts = false
        let restore = { [weak shortcutOwner] in
          if let shortcutOwner, shortcutOwner.viewIfLoaded?.window?.isKeyWindow == true,
            !shortcutOwner.isBeingDismissed, shortcutOwner.parent?.isBeingDismissed != true
          {
            shortcutOwner.becomeFirstResponder()
          }
        }
        let afterDismissal = { DispatchQueue.main.async { restore() } }
        if let animator { animator.addCompletion(afterDismissal) } else { afterDismissal() }
      }

      override func accessibilityActivate() -> Bool {
        guard isEnabled else { return false }
        performPrimaryAction()
        return true
      }
    }

    final class Button: MenuButton {
      private var source: MobilePanePartnerMenu?
      private var newTab = ""

      func show(_ next: MobilePanePartnerMenu, environment: NativeViewContext) {
        source = next
        semanticContentAttribute =
          environment.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
        newTab = String(localized: "New Tab", locale: environment.locale)
        let title =
          next.selection.flatMap { id in next.available.first { $0.id == id }?.displayTitle }
          ?? newTab
        if configuration?.title != title { configuration?.title = title }
        accessibilityLabel = String(localized: "Open in split", locale: environment.locale)
        accessibilityValue = title
        isEnabled = environment.isEnabled
      }

      func choices() -> [UIAction] {
        guard let source else { return [] }
        func choice(_ id: String?, title: String) -> UIAction {
          UIAction(title: title, state: id == source.selection ? .on : .off) { [weak self] _ in
            guard let current = self?.source,
              id == nil || current.available.contains(where: { $0.id == id })
            else { return }
            current.selection = id
          }
        }
        return [choice(nil, title: newTab)]
          + source.available.map { choice($0.id, title: $0.displayTitle) }
      }
    }
  }
#endif
