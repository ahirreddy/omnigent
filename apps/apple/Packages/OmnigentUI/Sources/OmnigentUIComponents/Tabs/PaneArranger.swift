import CoreGraphics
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
    self.layout = layout
    self.focused = focused
    self.title = title
    self.select = select
    self.apply = apply
    self.split = split
    self.available = available
    self.insert = insert
    self.hide = hide
    self.closeTitle = closeTitle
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
  fileprivate var source: PaneArrangerButton?
  fileprivate var context = NativeViewContext()
  fileprivate var platformState = PaneArrangementAnchorState()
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
  func refresh(_ view: PanePreviewView, context: Context) {
    view.show(self, in: context.environment)
  }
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
    highlight.cornerRadius = 5
    highlight.isHidden = true
    highlight.zPosition = 1
    addOverlayLayer(highlight)
  }

  func show(_ preview: PaneArrangementPreview, in environment: NativeViewContext) {
    select = preview.select
    move = preview.move
    let keys = preview.layout.keys
    if tree != preview.layout {
      endDrag()
      tree = preview.layout
      measured = nil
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
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if let region { highlight.frame = layerFrame(for: region) }
    highlight.isHidden = region == nil
    CATransaction.commit()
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
  fileprivate weak var owner: PanePreviewView?
  private var presentation: Presentation?
  fileprivate var dragState = PanePreviewDragState()

  init(key: String, owner: PanePreviewView) {
    self.key = key
    self.owner = owner
    super.init(frame: .zero)
    identify("arrange-pane-\(key)")
    configurePlatformButton()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  @objc fileprivate func activate() { owner?.activate(key) }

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
      primary = NativeColor.primaryText.resolved(in: environment)
      secondary = NativeColor.secondaryText.resolved(in: environment)
      accent = NativeColor.systemAccent.resolved(in: environment)
      badgeFill = NativeColor.secondaryText.applyingOpacity(0.12).resolved(in: environment)
      bold = environment.legibilityWeight == .bold
      locale = environment.locale
      fontSize = environment.font(.callout).pointSize
      badgeSize = environment.font(.caption2).pointSize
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
}

#if os(macOS)
  private struct PaneArrangementAnchorState {}

  extension PaneArrangementAnchor {
    func show(_ model: PaneArrangerButton?, in context: NativeViewContext) {
      self.source = model
      self.context = context
      self.context.presentationAnchor = self
      if content != nil { if model == nil { content = nil } else { open() } }
    }

    func open() {
      guard let source else { return }
      let sheet = MacPaneEditorSheet(source: source) { [weak self] in self?.content = nil }
      mount(sheet.panel, in: context)
    }
  }

  private struct PanePreviewDragState {
    var pressedAt: CGPoint?
    var dragging = false
  }

  extension PanePreviewButton {
    fileprivate func configurePlatformButton() {
      wantsLayer = true
      isBordered = false
      alignment = .center
      cell?.wraps = true
      target = self
      action = #selector(activate)
    }

    override func mouseDown(with event: NSEvent) {
      dragState.pressedAt = event.locationInWindow
      dragState.dragging = false
      highlight(true)
    }

    override func mouseDragged(with event: NSEvent) {
      guard let start = dragState.pressedAt, let owner else { return }
      let point = event.locationInWindow
      if !dragState.dragging && hypot(point.x - start.x, point.y - start.y) >= 4 {
        dragState.dragging = true
        highlight(false)
      }
      if dragState.dragging { owner.drag(key, to: owner.convert(point, from: nil), commit: false) }
    }

    override func mouseUp(with event: NSEvent) {
      guard dragState.pressedAt != nil, let owner else { return }
      dragState.pressedAt = nil
      highlight(false)
      let point = event.locationInWindow
      if dragState.dragging {
        dragState.dragging = false
        owner.drag(key, to: owner.convert(point, from: nil), commit: true)
      } else if bounds.contains(convert(point, from: nil)) {
        activate()
      }
    }

    override func cancelOperation(_ sender: Any?) {
      dragState.pressedAt = nil
      dragState.dragging = false
      highlight(false)
      owner?.endDrag()
    }
  }
#else
  private struct PaneArrangementAnchorState {
    var sheet: NativeSheet?
    weak var editor: BoundControl<MobilePaneLayoutEditor>?
    var afterDismiss: (() -> Void)?
  }

  extension PaneArrangementAnchor {
    func show(_ model: PaneArrangerButton?, in context: NativeViewContext) {
      self.source = model
      self.context = context
      self.context.presentationAnchor = self
      guard let model else {
        platformState.sheet?.dismiss()
        return
      }
      platformState.editor?.apply(controller(for: model), in: context)
    }

    func open() {
      guard let source, platformState.sheet == nil else { return }
      platformState.sheet = context.presentSheet(
        "Arrange Panes", showsDone: false,
        onDismiss: { [weak self] in
          guard let self else { return }
          platformState.sheet = nil
          let action = platformState.afterDismiss
          platformState.afterDismiss = nil
          action?()
        },
        content: { environment in
          let view = controller(for: source).makeView(in: environment)
          platformState.editor = view
          return view
        })
    }

    private func controller(for source: PaneArrangerButton) -> MobilePaneLayoutEditor {
      var close: ((String) -> Void)?
      if let closeTab = source.closeTab {
        close = { [weak self] key in
          self?.platformState.afterDismiss = { closeTab(key) }
          self?.platformState.sheet?.dismiss()
        }
      }
      return MobilePaneLayoutEditor(
        source: source, dismiss: { [weak self] in self?.platformState.sheet?.dismiss() },
        close: close)
    }
  }

  private struct PanePreviewDragState {}

  extension PanePreviewButton {
    fileprivate func configurePlatformButton() {
      addTarget(self, action: #selector(activate), for: .primaryActionTriggered)
      addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(pan(_:))))
      titleLabel?.numberOfLines = 2
      titleLabel?.textAlignment = .center
    }

    @objc private func pan(_ recognizer: UIPanGestureRecognizer) {
      guard let owner else { return }
      switch recognizer.state {
      case .began, .changed: owner.drag(key, to: recognizer.location(in: owner), commit: false)
      case .ended: owner.drag(key, to: recognizer.location(in: owner), commit: true)
      default: owner.endDrag()
      }
    }
  }
#endif
