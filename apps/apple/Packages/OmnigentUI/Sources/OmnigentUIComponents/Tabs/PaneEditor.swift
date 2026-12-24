import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Unified Arrange Panes editor shared by macOS sheet and iOS/iPadOS modal presentations.
final class PaneEditorView: NativeLayoutView {
  private static let swapOptionID = "\u{0}swap"
  private static let newTabOptionID = "\u{0}new-tab"
  #if os(macOS)
    private static let partnerPickerID = "arrange-partner"
  #else
    private static let partnerPickerID = "arrange-split-partner"
  #endif

  var dismiss: (((() -> Void)?) -> Void)?
  var closeOverride: ((String) -> Void)?

  private var source: PaneArrangerButton?
  private var environment = NativeViewContext()
  private var moveSource: String?
  private var placement: TabPaneEdge?
  private var partner: String?
  private var placementSignature: String?
  private var partnerSignature: String?

  let done = NativeButton("", role: .primary, id: "arrange-done")
  private let heading = NativeLabel(
    font: NativeFont.preferredFont(forTextStyle: .title2).boldVariant())
  private let selected = NativeLabel(font: .preferredFont(forTextStyle: .headline), lines: 1)
  private let instruction = NativeLabel(font: .preferredFont(forTextStyle: .callout))
  private let moveLabel = NativeLabel(font: .preferredFont(forTextStyle: .body))
  private let partnerLabel = NativeLabel(font: .preferredFont(forTextStyle: .body))
  private let preview = PanePreviewView(frame: .zero)
  private let presetsRow = NativeWrapRow(spacing: 8)
  private let operationsRow = NativeWrapRow(spacing: 8)
  private let splitRow = NativeWrapRow(spacing: 8)
  private let moveRow = NativeStack(.horizontal, spacing: 8, alignment: .center)
  private let cancelRow = NativeStack(.horizontal, spacing: 8, alignment: .center)
  private let selectionStack = NativeStack(.vertical, spacing: 8)
  private let partnerRow = NativeStack(.horizontal, spacing: 8, alignment: .center)
  private let separator = NativeRule(.horizontal)
  private let rootStack = NativeStack(.vertical, spacing: 14, insets: .init(20))

  private let move = NativeButton("", id: "arrange-move")
  private let hide = NativeButton("", id: "arrange-hide")
  private let close = NativeButton("", id: "arrange-close-pane")
  private let cancel = NativeButton("", id: "arrange-cancel-move")
  private let right = NativeButton("", symbol: "rectangle.split.2x1", id: "arrange-split-right")
  private let down = NativeButton("", symbol: "rectangle.split.1x2", id: "arrange-split-down")
  private let placementPicker = NativeChoicePicker(id: "arrange-placement")
  private let partnerPicker = NativeChoicePicker(id: PaneEditorView.partnerPickerID)
  private var presetButtons: [PaneArrangement: NativeButton] = [:]

  override init(frame: CGRect) {
    super.init(frame: frame)
    heading.isHeading = true
    selected.isHeading = true
    let handlers: [(NativeButton, @MainActor () -> Void)] = [
      (done, { [weak self] in self?.dismiss?(nil) }),
      (move, { [weak self] in self?.beginMove() }),
      (hide, { [weak self] in if let source = self?.source { source.hide?(source.focused) } }),
      (close, { [weak self] in self?.closePane() }),
      (cancel, { [weak self] in self?.cancelMove() }),
      (right, { [weak self] in self?.addSplit(.right) }),
      (down, { [weak self] in self?.addSplit(.below) }),
    ]
    for (button, handler) in handlers { button.onPress = handler }
    placementPicker.onSelect = { [weak self] chosen in
      self?.placement = chosen == Self.swapOptionID ? nil : TabPaneEdge(rawValue: chosen)
      self?.refresh()
    }
    partnerPicker.onSelect = { [weak self] chosen in
      guard let self else { return }
      partner =
        chosen == Self.newTabOptionID
        ? nil : (source?.available.contains(where: { $0.id == chosen }) == true ? chosen : partner)
      refresh()
    }

    let presets: [NativeButton] = PaneArrangement.allCases.map { preset in
      let button = NativeButton(
        "", symbol: preset.symbol, id: "arrange-preset-\(preset.rawValue)"
      ) { [weak self] in self?.applyPreset(preset) }
      presetButtons[preset] = button
      return button
    }
    #if os(iOS)
      for button in presets + [move, hide, close, cancel, right, down] {
        var config = button.configuration ?? .plain()
        config.background.backgroundColor = .tertiarySystemFill
        config.background.cornerRadius = 8
        config.imagePadding = 6
        config.contentInsets = .init(top: 8, leading: 12, bottom: 8, trailing: 12)
        button.configuration = config
      }
    #endif
    presetsRow.setViews(presets)
    operationsRow.setViews([move, hide, close])
    splitRow.setViews([right, down])

    let header = NativeStack(.horizontal, spacing: 8, alignment: .center)
    header.append(heading, share: 1)
    header.append(done)
    moveRow.setViews([moveLabel, placementPicker])
    moveRow.appendSpace()
    cancelRow.append(instruction, share: 1)
    cancelRow.append(cancel)
    selectionStack.setViews([selected, operationsRow])
    partnerRow.setViews([partnerLabel, partnerPicker])
    partnerRow.appendSpace()

    rootStack.setViews([header, presetsRow])
    rootStack.append(PanePreviewSlot(preview: preview), share: 1)
    for row in [moveRow as NativeView, cancelRow, selectionStack, separator, partnerRow, splitRow] {
      rootStack.append(row)
    }
    addSubview(rootStack)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    rootStack.preferredSize(in: limit)
  }

  override func arrange(in rect: CGRect) { rootStack.place(in: rect) }

  private func text(_ resource: LocalizedStringResource) -> String {
    var copy = resource
    copy.locale = environment.locale
    return String(localized: copy)
  }

  func show(_ source: PaneArrangerButton, in environment: NativeViewContext) {
    self.source = source
    self.environment = environment
    #if os(iOS)
      semanticContentAttribute =
        environment.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      isUserInteractionEnabled = environment.isEnabled
    #endif
    if let moveSource, !source.layout.keys.contains(moveSource) { self.moveSource = nil }
    if let partner, !source.available.contains(where: { $0.id == partner }) { self.partner = nil }
    refresh()
  }

  private func refresh() {
    guard let source else { return }
    let count = source.layout.keys.count
    let isMoving = moveSource != nil

    heading.value = text("Arrange Panes")
    #if os(macOS)
      unsafe window?.title = heading.value
    #endif
    done.setTitle(text("Done"))

    presetsRow.isHidden = count < 2
    for (preset, button) in presetButtons {
      button.setTitle(text(LocalizedStringResource(stringLiteral: preset.rawValue)))
      button.isHidden = preset == .grid && count < 3
    }

    selectionStack.isHidden = isMoving
    let focusedTitle = source.title(source.focused)
    selected.value = focusedTitle
    selected.setToolTip(focusedTitle)
    move.setTitle(text("Move or Swap…"))
    move.isHidden = count < 2
    hide.setTitle(text("Hide Pane"))
    hide.setHelp(text("Keep this tab open in the tab strip"))
    hide.isHidden = count < 2 || source.hide == nil
    close.setTitle(text(source.closeTitle))
    close.setHelp(focusedTitle)
    close.isHidden = closeOverride == nil && source.closeTab == nil
    operationsRow.isHidden = move.isHidden && hide.isHidden && close.isHidden

    moveRow.isHidden = !isMoving
    cancelRow.isHidden = !isMoving
    if let moveSource {
      let prompt = text("Move \(source.title(moveSource))")
      moveLabel.value = prompt
      let options =
        [(Self.swapOptionID, text("Swap positions"))]
        + TabPaneEdge.allCases.map {
          ($0.rawValue, text(LocalizedStringResource(stringLiteral: $0.label)))
        }
      syncPicker(
        placementPicker, signature: &placementSignature, options: options,
        selected: placement?.rawValue ?? Self.swapOptionID, label: prompt)
    }
    instruction.value = text("Choose a destination pane in the layout.")
    cancel.setTitle(text("Cancel Move"))

    let hideSplits = isMoving || source.split == nil
    splitRow.isHidden = hideSplits
    separator.isHidden = hideSplits
    partnerRow.isHidden = hideSplits || source.available.isEmpty || source.insert == nil
    right.setTitle(text("Split Right"))
    down.setTitle(text("Split Down"))
    let openInSplit = text("Open in split")
    partnerLabel.value = openInSplit
    if !partnerRow.isHidden {
      let options =
        [(Self.newTabOptionID, text("New Tab"))]
        + source.available.map { ($0.id, $0.displayTitle) }
      syncPicker(
        partnerPicker, signature: &partnerSignature, options: options,
        selected: partner ?? Self.newTabOptionID, label: openInSplit)
      partnerPicker.isEnabled = environment.isEnabled
    }

    preview.show(
      PaneArrangementPreview(
        layout: source.layout, focused: moveSource ?? source.focused, title: source.title,
        select: { [weak self] in self?.choose($0) },
        move: { [weak self] in self?.applyMove($0, to: $1, edge: $2) }),
      in: environment)
    invalidateMeasurement()
  }

  private func syncPicker(
    _ picker: NativeChoicePicker, signature: inout String?,
    options: [(id: String, title: String)], selected: String, label: String
  ) {
    let next = options.map { "\($0.id)\u{1F}\($0.title)" }.joined(separator: "\u{1E}")
    if signature != next {
      signature = next
      picker.items = options.map { NativeMenuItem(title: $0.title, identifier: $0.id) }
    }
    picker.selectedID = selected
    picker.configureAccessibility(label: label, value: picker.selectedTitle)
  }

  private func addSplit(_ edge: TabPaneEdge) {
    guard let source else { return }
    let chosenPartner = partner
    partner = nil
    if let chosenPartner, source.available.contains(where: { $0.id == chosenPartner }),
      let insert = source.insert
    {
      insert(chosenPartner, source.focused, edge)
    } else {
      source.split?(source.focused, edge.axis)
    }
    refresh()
  }

  private func closePane() {
    guard let source else { return }
    let id = source.focused
    if let closeOverride {
      closeOverride(id)
    } else if let closeTab = source.closeTab {
      dismiss? { closeTab(id) }
    }
  }

  private func applyPreset(_ preset: PaneArrangement) {
    guard let source else { return }
    moveSource = nil
    source.apply(source.layout.arranged(preset), source.focused)
    refresh()
  }

  private func beginMove() {
    moveSource = source?.focused
    placement = nil
    refresh()
    #if os(iOS)
      unsafe UIAccessibility.post(notification: .layoutChanged, argument: placementPicker)
    #endif
  }

  private func cancelMove() {
    moveSource = nil
    refresh()
    #if os(iOS)
      unsafe UIAccessibility.post(notification: .layoutChanged, argument: move)
    #endif
  }

  private func choose(_ id: String) {
    if let moveSource {
      if moveSource != id { applyMove(moveSource, to: id, edge: placement) }
    } else {
      source?.select(id)
    }
  }

  private func applyMove(_ id: String, to target: String, edge: TabPaneEdge?) {
    guard let source else { return }
    moveSource = nil
    source.apply(source.layout.moving(id, to: target, edge: edge), id)
    refresh()
  }
}

private final class PanePreviewSlot: NativeLayoutView {
  private let preview: PanePreviewView

  init(preview: PanePreviewView) {
    self.preview = preview
    super.init(frame: .zero)
    addSubview(preview)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: limit.width ?? 490, height: max(110, limit.height ?? 156))
  }

  override func arrange(in rect: CGRect) { preview.place(in: rect) }
}

// MARK: - Platform Sheet Entrypoints

#if os(macOS)
  /// Presents the workspace editor on the initiating workspace window.
  struct MacPaneEditorSheet {
    let source: PaneArrangerButton
    let dismissed: () -> Void

    var panel: MacAttachedPanel<Panel> {
      MacAttachedPanel<Panel> { dismiss in
        let panel = Panel()
        panel.editor.dismiss = dismiss
        return panel
      } update: { panel, environment in
        panel.editor.show(source, in: environment)
      } dismissed: {
        dismissed()
      }
    }

    final class Panel: NSPanel {
      let editor = PaneEditorView()

      init() {
        super.init(
          contentRect: CGRect(x: 0, y: 0, width: 530, height: 445),
          styleMask: [.titled], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isRestorable = false
        contentView = editor
        defaultButtonCell = editor.done.cell as? NSButtonCell
        initialFirstResponder = editor.done
        setAccessibilityIdentifier("arrange-panes-sheet")
      }

      override func cancelOperation(_ sender: Any?) { sheetParent?.endSheet(self) }
    }
  }
#else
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
    private let editorView = PaneEditorView(frame: .zero)
    private lazy var scrollPane = NativeScrollPane(content: editorView)
    private var configuration: MobilePaneLayoutEditor?

    override var canBecomeFirstResponder: Bool { true }

    override func viewDidLoad() {
      super.viewDidLoad()
      view.backgroundColor = .systemBackground
      scrollPane.scrollView.alwaysBounceVertical = false
      scrollPane.scrollView.identify("arrange-scroll")
      view.addSubview(scrollPane)
      for input in [UIKeyCommand.inputEscape, "\r"] {
        addKeyCommand(
          UIKeyCommand(input: input, modifierFlags: [], action: #selector(dismissFromKey(_:))))
      }
    }

    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      scrollPane.place(in: view.safeAreaLayoutGuide.layoutFrame)
    }

    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      becomeFirstResponder()
    }

    func show(_ next: MobilePaneLayoutEditor, in environment: NativeViewContext) {
      loadViewIfNeeded()
      configuration = next
      editorView.dismiss = { completion in
        next.dismiss()
        completion?()
      }
      editorView.closeOverride = next.close
      editorView.show(next.source, in: environment)
    }

    @objc private func dismissFromKey(_ command: UIKeyCommand) { configuration?.dismiss() }

    override func accessibilityPerformEscape() -> Bool {
      configuration?.dismiss()
      return true
    }
  }
#endif
