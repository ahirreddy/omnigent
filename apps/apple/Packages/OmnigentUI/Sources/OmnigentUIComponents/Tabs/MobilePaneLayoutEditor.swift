#if os(iOS)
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
#endif
