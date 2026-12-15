#if os(iOS)
  import OmnigentPlatform
  import UIKit

  final class MobileDiffHeaderView: WorkspaceDocumentHeader {
    private let added = WorkspaceLabel(style: .caption, lines: 1)
    private let removed = WorkspaceLabel(style: .caption, lines: 1)
    private let position = WorkspaceLabel(style: .caption, secondary: true, lines: 1)
    private let previous = WorkspaceButton("Previous change", symbol: "chevron.up", iconOnly: true)
    private let forwardButton = WorkspaceButton(
      "Next change", symbol: "chevron.down", iconOnly: true)
    private let modes = WorkspaceMenuButton()
    private let options = WorkspaceMenuButton()

    func show(_ model: DiffHeader, direction: InterfaceDirection) {
      added.textColor = .systemGreen
      removed.textColor = .systemRed
      added.value = "+\(model.added)"
      removed.value = "-\(model.removed)"
      position.value = model.navigator.label
      previous.isEnabled = model.navigator.total > 0
      forwardButton.isEnabled = previous.isEnabled
      previous.invoke = { model.move(false) }
      forwardButton.invoke = { model.move(true) }
      modes.show(model.mode.title, symbol: "chevron.down")
      modes.accessibilityLabel = "Layout"
      modes.accessibilityValue = model.mode.title
      modes.commands = {
        DiffLayoutMode.allCases.map { mode in
          WorkspaceCommand(title: mode.title, selected: mode == model.mode) { model.choose(mode) }
        }
      }
      options.show("File actions", symbol: "ellipsis.circle", iconOnly: true)
      options.commands = { model.fileMenu().commandGroups.flatMap { $0 } }
      var context = NativeViewContext(view: self)
      context.layoutDirection = direction
      configure(
        symbol: model.symbol, name: model.name, path: model.path,
        actions: [added, removed, position, previous, forwardButton, modes, options],
        context: context)
    }
  }
#endif
