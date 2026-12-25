import CoreGraphics
import Foundation
public import OmnigentPlatform
import QuartzCore

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Toolbar control that opens the live Arrange Panes layout editor.
public struct PaneArrangerButton {
  let layout: PaneLayout<String>
  let focused: String
  let title: (String) -> String
  let select: (String) -> Void
  let apply: (PaneLayout<String>, String) -> Void
  let split: ((String, TerminalSplitAxis) -> Void)?
  let available: [TabItemState]
  let insert: ((String, String, TabPaneEdge) -> Void)?
  let hide: ((String) -> Void)?
  let closeTitle: LocalizedStringResource
  let closeTab: ((String) -> Void)?

  /// Creates the layout control for the currently visible panes.
  public init(
    layout: PaneLayout<String>, focused: String, title: @escaping (String) -> String,
    select: @escaping (String) -> Void, apply: @escaping (PaneLayout<String>, String) -> Void,
    split: ((String, TerminalSplitAxis) -> Void)? = nil, available: [TabItemState] = [],
    insert: ((String, String, TabPaneEdge) -> Void)? = nil, hide: ((String) -> Void)? = nil,
    closeTitle: LocalizedStringResource = "Close Tab", closeTab: ((String) -> Void)? = nil
  ) {
    (self.layout, self.focused, self.available, self.closeTitle) = (
      layout, focused, available, closeTitle
    )
    self.title = title
    self.select = select
    self.apply = apply
    self.split = split
    self.insert = insert
    self.hide = hide
    self.closeTab = closeTab
  }

  /// Creates the layout button and its window-bound editor anchor.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let anchor = PaneArrangementAnchor(frame: .zero)
    let button = ContentAction("Layout", symbol: "rectangle.3.group", iconOnly: true, in: context) {
      [weak anchor] in anchor?.open()
    }
    button.explain("Arrange Panes")
    button.identify("arrange-panes")
    button.addSubview(anchor)
    anchor.show(self, in: context)
    return button
  }

  /// Updates the open editor when panes change.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    view.subviews.compactMap { $0 as? PaneArrangementAnchor }.first?.show(self, in: context)
    (view as? ContentAction)?.isEnabled = context.isEnabled
  }
}

final class PaneArrangementAnchor: NativeSlot {
  private var source: PaneArrangerButton?
  private var context = NativeViewContext()
  #if os(iOS)
    private var sheet: NativeSheet?
    private weak var editor: BoundControl<MobilePaneLayoutEditor>?
    private var afterDismiss: (() -> Void)?
  #endif

  func show(_ model: PaneArrangerButton?, in context: NativeViewContext) {
    (source, self.context) = (model, context)
    self.context.presentationAnchor = self
    #if os(macOS)
      if content != nil { if model == nil { content = nil } else { open() } }
    #else
      guard let model else {
        sheet?.dismiss()
        return
      }
      editor?.apply(controller(for: model), in: context)
    #endif
  }

  func open() {
    #if os(macOS)
      guard let source else { return }
      mount(
        MacPaneEditorSheet(source: source) { [weak self] in self?.content = nil }.panel, in: context
      )
    #else
      guard let source, sheet == nil else { return }
      sheet = context.presentSheet(
        "Arrange Panes", showsDone: false,
        onDismiss: { [weak self] in
          guard let self else { return }
          let action = afterDismiss
          sheet = nil
          afterDismiss = nil
          action?()
        },
        content: { environment in
          let view = controller(for: source).makeView(in: environment)
          editor = view
          return view
        })
    #endif
  }

  #if os(iOS)
    private func controller(for source: PaneArrangerButton) -> MobilePaneLayoutEditor {
      var close: ((String) -> Void)?
      if let closeTab = source.closeTab {
        close = { [weak self] key in
          self?.afterDismiss = { closeTab(key) }
          self?.sheet?.dismiss()
        }
      }
      return MobilePaneLayoutEditor(
        source: source, dismiss: { [weak self] in self?.sheet?.dismiss() }, close: close)
    }
  #endif
}

struct PaneArrangementPreview: NativeControlConfiguration {
  let layout: PaneLayout<String>
  let focused: String
  let title: (String) -> String
  let select: (String) -> Void
  let move: (String, String, TabPaneEdge?) -> Void
  typealias Coordinator = Void
  typealias Control = PanePreviewView
  func makeControl(context: Context) -> PanePreviewView { PanePreviewView(frame: .zero) }
  func refresh(_ view: PanePreviewView, context: Context) { view.show(self, in: context.environment) }
}

final class PanePreviewView: NativeLayoutView {
  private var tree: PaneLayout<String>?
  private var frames: [PaneGeometry<String>.Pane] = []
  private var measured: CGRect?
  private(set) var buttons: [String: PanePreviewButton] = [:]
  private let highlight = CALayer()
  private(set) var highlightedRegion: CGRect?
  private var select: ((String) -> Void)?
  private var move: ((String, String, TabPaneEdge?) -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    (highlight.cornerRadius, highlight.isHidden, highlight.zPosition) = (5, true, 1)
    addOverlayLayer(highlight)
  }

  func show(_ preview: PaneArrangementPreview, in environment: NativeViewContext) {
    select = preview.select
    move = preview.move
    let keys = preview.layout.keys
    if tree != preview.layout {
      endDrag()
      (tree, measured) = (preview.layout, nil)
      let visible = Set(keys)
      for key in buttons.keys where !visible.contains(key) {
        buttons.removeValue(forKey: key)?.removeFromSuperview()
      }
      for key in keys where buttons[key] == nil {
        let button = PanePreviewButton(key: key, owner: self)
        buttons[key] = button
        addSubview(button)
      }
      setAccessibleElements(keys.compactMap { buttons[$0] })
      placeButtons()
    }
    let style = PanePreviewButton.Style(environment)
    highlight.backgroundColor = style.accent.cgColor.copy(alpha: 0.26)
    for (index, key) in keys.enumerated() {
      buttons[key]?.show(
        title: preview.title(key), number: keys.count > 1 ? index + 1 : nil,
        selected: key == preview.focused, style: style)
    }
  }

  func activate(_ key: String) { if buttons[key] != nil { select?(key) } }

  func drag(_ source: String, to location: CGPoint, commit: Bool) {
    placeButtons()
    guard buttons[source] != nil, let hit = TabTileDrop.find(in: frames, at: location),
      hit.id != source
    else {
      endDrag()
      return
    }
    if commit {
      endDrag()
      move?(source, hit.id, hit.isCenter ? nil : hit.edge)
    } else {
      setHighlight(hit.highlight)
    }
  }

  func endDrag() { setHighlight(nil) }

  private func setHighlight(_ region: CGRect?) {
    guard highlightedRegion != region else { return }
    highlightedRegion = region
    withoutLayerAnimations {
      if let region { highlight.frame = layerFrame(for: region) }
      highlight.isHidden = region == nil
    }
  }

  private func placeButtons() {
    guard measured != bounds, let tree else { return }
    measured = bounds
    endDrag()
    frames = tree.geometry(in: bounds).panes
    for pane in frames {
      let frame = pane.frame
      buttons[pane.key]?.place(
        in: frame.insetBy(dx: min(2, frame.width / 2), dy: min(2, frame.height / 2)))
    }
  }

  override func arrange(in rect: CGRect) { placeButtons() }
}

final class PanePreviewButton: ContentButton {
  let key: String
  private weak var owner: PanePreviewView?
  private var presentation: Presentation?
  #if os(macOS)
    private var pressedAt: CGPoint?
    private var dragging = false
  #endif

  init(key: String, owner: PanePreviewView) {
    (self.key, self.owner) = (key, owner)
    super.init(frame: .zero)
    identify("arrange-pane-\(key)")
    #if os(macOS)
      (wantsLayer, isBordered, alignment, target, action) = (
        true, false, .center, self, #selector(activate)
      )
      cell?.wraps = true
    #else
      addTarget(self, action: #selector(activate), for: .primaryActionTriggered)
      addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(pan(_:))))
      titleLabel?.numberOfLines = 2
      titleLabel?.textAlignment = .center
    #endif
  }
  @available(*, unavailable) required init?(coder: NSCoder) { nil }
  @objc private func activate() { owner?.activate(key) }

  struct Style: Equatable {
    let primary: NativeColor
    let secondary: NativeColor
    let accent: NativeColor
    let badgeFill: NativeColor
    let fontSize: CGFloat
    let badgeSize: CGFloat
    let bold: Bool
    let locale: Locale

    init(_ environment: NativeViewContext) {
      (primary, secondary, accent, badgeFill, bold, locale, fontSize, badgeSize) = (
        NativeColor.primaryText.resolved(in: environment),
        NativeColor.secondaryText.resolved(in: environment),
        NativeColor.systemAccent.resolved(in: environment),
        NativeColor.secondaryText.applyingOpacity(0.12).resolved(in: environment),
        environment.legibilityWeight == .bold, environment.locale,
        environment.font(.callout).pointSize, environment.font(.caption2).pointSize
      )
    }
  }

  private struct Presentation: Equatable {
    let title: String
    let number: Int?
    let selected: Bool
    let style: Style

    var label: NSAttributedString {
      let text = NSMutableAttributedString(string: "")
      if let number {
        text.append(
          NSAttributedString(
            string: " \(number) ",
            attributes: [
              .font: NativeFont.monospacedDigit(size: style.badgeSize, weight: .semibold),
              .foregroundColor: style.primary, .backgroundColor: style.badgeFill,
            ]))
        text.append(NSAttributedString(string: " "))
      }
      text.append(
        NSAttributedString(
          string: title,
          attributes: [
            .foregroundColor: style.primary,
            .font: NativeFont.systemFont(
              ofSize: style.fontSize, weight: selected || style.bold ? .semibold : .regular),
          ]))
      return text
    }
  }

  func show(title: String, number: Int?, selected: Bool, style: Style) {
    let next = Presentation(title: title, number: number, selected: selected, style: style)
    guard next != presentation else { return }
    presentation = next
    let tone = selected ? style.accent : style.secondary
    setSurface(
      background: tone.withAlphaComponent(selected ? 0.13 : 0.09),
      border: tone.withAlphaComponent(selected ? 1 : 0.35), borderWidth: 1, cornerRadius: 5,
      continuous: false)
    let accessibility =
      number.map { "\(String(localized: "Pane \($0)", locale: style.locale)), \(title)" } ?? title
    configureAccessibility(label: accessibility, role: .button, selected: selected)
    setAttributedLabel(next.label)
    setToolTip(title)
  }

  #if os(macOS)
    override func mouseDown(with event: NSEvent) {
      (pressedAt, dragging) = (event.locationInWindow, false)
      highlight(true)
    }

    override func mouseDragged(with event: NSEvent) {
      guard let start = pressedAt, let owner else { return }
      let point = event.locationInWindow
      if !dragging && hypot(point.x - start.x, point.y - start.y) >= 4 {
        dragging = true
        highlight(false)
      }
      if dragging { owner.drag(key, to: owner.convert(point, from: nil), commit: false) }
    }

    override func mouseUp(with event: NSEvent) {
      guard pressedAt != nil, let owner else { return }
      pressedAt = nil
      highlight(false)
      let point = event.locationInWindow
      if dragging {
        dragging = false
        owner.drag(key, to: owner.convert(point, from: nil), commit: true)
      } else if bounds.contains(convert(point, from: nil)) {
        activate()
      }
    }

    override func cancelOperation(_ sender: Any?) {
      (pressedAt, dragging) = (nil, false)
      highlight(false)
      owner?.endDrag()
    }
  #else
    @objc private func pan(_ recognizer: UIPanGestureRecognizer) {
      guard let owner else { return }
      switch recognizer.state {
      case .began, .changed: owner.drag(key, to: recognizer.location(in: owner), commit: false)
      case .ended: owner.drag(key, to: recognizer.location(in: owner), commit: true)
      default: owner.endDrag()
      }
    }
  #endif
}

final class PaneEditorView: NativeLayoutView {
  private static let swapOptionID = "\u{0}swap"
  private static let newTabOptionID = "\u{0}new-tab"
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
  private let partnerPicker = NativeChoicePicker(id: TabPlatform.partnerPickerID)
  private var presetButtons: [PaneArrangement: NativeButton] = [:]

  override init(frame: CGRect) {
    super.init(frame: frame)
    (heading.isHeading, selected.isHeading) = (true, true)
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
    let presets = PaneArrangement.allCases.map { preset -> NativeButton in
      let button = NativeButton("", symbol: preset.symbol, id: "arrange-preset-\(preset.rawValue)")
      { [weak self] in self?.applyPreset(preset) }
      presetButtons[preset] = button
      return button
    }
    TabPlatform.stylePaneEditorActionButtons(presets + [move, hide, close, cancel, right, down])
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
    (self.source, self.environment) = (source, environment)
    setLayoutDirectionRTL(environment.isRightToLeft)
    setInteractionEnabled(environment.isEnabled)
    if let moveSource, !source.layout.keys.contains(moveSource) { self.moveSource = nil }
    if let partner, !source.available.contains(where: { $0.id == partner }) { self.partner = nil }
    refresh()
  }

  private func refresh() {
    guard let source else { return }
    let (count, isMoving, focusedTitle) = (
      source.layout.keys.count, moveSource != nil, source.title(source.focused)
    )
    heading.value = text("Arrange Panes")
    setWindowTitle(heading.value)
    done.setTitle(text("Done"))
    presetsRow.isHidden = count < 2
    for (preset, button) in presetButtons {
      button.setTitle(text(LocalizedStringResource(stringLiteral: preset.rawValue)))
      button.isHidden = preset == .grid && count < 3
    }
    (selectionStack.isHidden, selected.value) = (isMoving, focusedTitle)
    selected.setToolTip(focusedTitle)
    move.setTitle(text("Move or Swap…"))
    hide.setTitle(text("Hide Pane"))
    hide.setHelp(text("Keep this tab open in the tab strip"))
    close.setTitle(text(source.closeTitle))
    close.setHelp(focusedTitle)
    (move.isHidden, hide.isHidden, close.isHidden, moveRow.isHidden, cancelRow.isHidden) = (
      count < 2, count < 2 || source.hide == nil, closeOverride == nil && source.closeTab == nil,
      !isMoving, !isMoving
    )
    operationsRow.isHidden = move.isHidden && hide.isHidden && close.isHidden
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
    (splitRow.isHidden, separator.isHidden, partnerRow.isHidden) = (
      hideSplits, hideSplits, hideSplits || source.available.isEmpty || source.insert == nil
    )
    right.setTitle(text("Split Right"))
    down.setTitle(text("Split Down"))
    let openInSplit = text("Open in split")
    partnerLabel.value = openInSplit
    if !partnerRow.isHidden {
      let options =
        [(Self.newTabOptionID, text("New Tab"))] + source.available.map { ($0.id, $0.displayTitle) }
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
    if let closeOverride {
      closeOverride(source.focused)
    } else if let closeTab = source.closeTab {
      dismiss? { closeTab(source.focused) }
    }
  }

  private func applyPreset(_ preset: PaneArrangement) {
    guard let source else { return }
    moveSource = nil
    source.apply(source.layout.arranged(preset), source.focused)
    refresh()
  }

  private func beginMove() {
    (moveSource, placement) = (source?.focused, nil)
    refresh()
    announceLayoutChange(focusing: placementPicker)
  }

  private func cancelMove() {
    moveSource = nil
    refresh()
    announceLayoutChange(focusing: move)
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
  @available(*, unavailable) required init?(coder: NSCoder) { nil }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: limit.width ?? 490, height: max(110, limit.height ?? 156))
  }
  override func arrange(in rect: CGRect) { preview.place(in: rect) }
}

#if os(macOS)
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
      } dismissed: { dismissed() }
    }

    final class Panel: NSPanel {
      let editor = PaneEditorView(frame: .zero)

      init() {
        super.init(
          contentRect: CGRect(x: 0, y: 0, width: 530, height: 445),
          styleMask: [.titled], backing: .buffered, defer: false)
        (isReleasedWhenClosed, isRestorable, contentView, defaultButtonCell, initialFirstResponder) =
          (false, false, editor, editor.done.cell as? NSButtonCell, editor.done)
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
    func makeControl(context: Context) -> MobilePaneEditorController { MobilePaneEditorController() }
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
      (view.backgroundColor, scrollPane.scrollView.alwaysBounceVertical) = (.systemBackground, false)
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
