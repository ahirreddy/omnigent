public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// A live map for arranging the panes of a workspace or a session grid.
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
  /// Create the layout control for the panes currently visible.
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
    let anchor = PaneArrangementAnchor()
    let button = ContentAction(
      "Layout", symbol: "rectangle.3.group", iconOnly: true, in: context
    ) { [weak anchor] in
      anchor?.open()
    }
    button.explain("Arrange Panes")
    button.identify("arrange-panes")
    button.addSubview(anchor)
    anchor.show(self, in: context)
    return button
  }

  /// Updates the open editor when panes change.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    let anchor = view.subviews.compactMap { $0 as? PaneArrangementAnchor }.first
    anchor?.show(self, in: context)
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
    self.source = model
    self.context = context
    self.context.presentationAnchor = self
    #if os(macOS)
      if content != nil {
        if model == nil { content = nil } else { open() }
      }
    #else
      guard let model else {
        sheet?.dismiss()
        return
      }
      editor?.apply(controller(for: model), in: context)
    #endif
  }

  func open() {
    guard let source else { return }
    #if os(macOS)
      let sheet = MacPaneEditorSheet(source: source) { [weak self] in self?.content = nil }
      mount(sheet.panel, in: context)
    #else
      guard sheet == nil else { return }
      sheet = context.presentSheet(
        "Arrange Panes", showsDone: false,
        onDismiss: { [weak self] in
          guard let self else { return }
          sheet = nil
          let action = afterDismiss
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
      MobilePaneLayoutEditor(
        source: source, dismiss: { [weak self] in self?.sheet?.dismiss() },
        close: source.closeTab.map { close in
          { [weak self] key in
            // The tab can need a confirmation sheet of its own.
            self?.afterDismiss = { close(key) }
            self?.sheet?.dismiss()
          }
        })
    }
  #endif
}

// MARK: - PaneArrangementPreview

#if os(macOS)
  typealias PanePreviewViewBase = NSView
#else
  typealias PanePreviewViewBase = UIView
#endif

/// The map in Arrange Panes. The surrounding sheet supplies the current selection and commands.
struct PaneArrangementPreview {
  let layout: PaneLayout<String>
  let focused: String
  let title: (String) -> String
  let select: (String) -> Void
  let move: (String, String, TabPaneEdge?) -> Void
}

#if os(macOS)
  extension PaneArrangementPreview: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = PanePreviewView
    func makeControl(context: Context) -> PanePreviewView { PanePreviewView(frame: .zero) }
    func refresh(_ view: PanePreviewView, context: Context) {
      view.show(self, in: context.environment)
    }
  }
#else
  extension PaneArrangementPreview: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = PanePreviewView
    func makeControl(context: Context) -> PanePreviewView { PanePreviewView(frame: .zero) }
    func refresh(_ view: PanePreviewView, context: Context) {
      view.show(self, in: context.environment)
    }
  }
#endif

final class PanePreviewView: PanePreviewViewBase {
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
    #if os(macOS)
      wantsLayer = true
      layer?.addSublayer(highlight)
      setAccessibilityElement(false)
    #else
      layer.addSublayer(highlight)
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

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
      let order = keys.compactMap { buttons[$0] }
      #if os(macOS)
        setAccessibilityChildren(order)
      #else
        accessibilityElements = order
      #endif
      placeButtons()
    }
    let style = PanePreviewButton.Style(environment)
    let tint = style.accent.cgColor
    highlight.backgroundColor = tint.copy(alpha: 0.26)
    for (index, key) in keys.enumerated() {
      buttons[key]?.show(
        title: preview.title(key), number: keys.count > 1 ? index + 1 : nil,
        selected: key == preview.focused, style: style)
    }
  }

  func activate(_ key: String) {
    if buttons[key] != nil { select?(key) }
  }

  func drag(_ source: String, to location: CGPoint, commit: Bool) {
    placeButtons()
    guard buttons[source] != nil,
      let hit = TabTileDrop.find(in: frames, at: location), hit.id != source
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
    if let region {
      #if os(macOS)
        highlight.frame = convertToLayer(region)
      #else
        highlight.frame = region
      #endif
    }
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
      let insetX = min(2, frame.width / 2)
      let insetY = min(2, frame.height / 2)
      buttons[pane.key]?.frame = frame.insetBy(dx: insetX, dy: insetY)
    }
  }

  #if os(macOS)
    override var isFlipped: Bool { true }
    override func layout() {
      super.layout()
      placeButtons()
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      placeButtons()
    }
  #endif
}

// MARK: - PanePreviewButton

#if os(macOS)
  typealias PanePreviewButtonBase = MacPressButton
#else
  typealias PanePreviewButtonBase = TouchPrimaryActionButton
#endif

/// A keyboard- and VoiceOver-accessible pane target that also tracks a drag within the map.
final class PanePreviewButton: PanePreviewButtonBase {
  let key: String
  private weak var owner: PanePreviewView?
  private var presentation: Presentation?
  #if os(macOS)
    private var pressedAt: CGPoint?
    private var dragging = false
  #endif

  init(key: String, owner: PanePreviewView) {
    self.key = key
    self.owner = owner
    super.init(frame: .zero)
    #if os(macOS)
      wantsLayer = true
      isBordered = false
      alignment = .center
      cell?.wraps = true
      target = self
      action = #selector(activate)
      setAccessibilityIdentifier("arrange-pane-\(key)")
    #else
      addTarget(self, action: #selector(activate), for: .primaryActionTriggered)
      addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(pan(_:))))
      titleLabel?.numberOfLines = 2
      titleLabel?.textAlignment = .center
      accessibilityIdentifier = "arrange-pane-\(key)"
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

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
      primary = NativeColor.primaryText.resolved(in: environment)
      secondary = NativeColor.secondaryText.resolved(in: environment)
      accent = NativeColor.systemAccent.resolved(in: environment)
      badgeFill = NativeColor.secondaryText.applyingOpacity(0.12).resolved(in: environment)
      bold = environment.legibilityWeight == .bold
      locale = environment.locale
      #if os(macOS)
        fontSize = NSFont.preferredFont(forTextStyle: .callout).pointSize
        badgeSize = NSFont.preferredFont(forTextStyle: .caption2).pointSize
      #else
        let traits = UITraitCollection(
          preferredContentSizeCategory: environment.dynamicTypeSize.category)
        fontSize = UIFont.preferredFont(forTextStyle: .callout, compatibleWith: traits).pointSize
        badgeSize = UIFont.preferredFont(forTextStyle: .caption2, compatibleWith: traits).pointSize
      #endif
    }
  }

  private struct Presentation: Equatable {
    let title: String
    let number: Int?
    let selected: Bool
    let style: Style

    var label: NSAttributedString {
      let primary = style.primary
      let text = NSMutableAttributedString(string: "")
      if let number {
        text.append(
          NSAttributedString(
            string: " \(number) ",
            attributes: [
              .font: PlatformFont.monospacedDigitSystemFont(
                ofSize: style.badgeSize, weight: .semibold),
              .foregroundColor: primary, .backgroundColor: style.badgeFill,
            ]))
        text.append(NSAttributedString(string: " "))
      }
      text.append(
        NSAttributedString(
          string: title,
          attributes: [
            .foregroundColor: primary,
            .font: PlatformFont.systemFont(
              ofSize: style.fontSize, weight: selected || style.bold ? .semibold : .regular),
          ]))
      return text
    }
  }

  func show(title: String, number: Int?, selected: Bool, style: Style) {
    let next = Presentation(title: title, number: number, selected: selected, style: style)
    guard next != presentation else { return }
    presentation = next
    let color = (selected ? style.accent : style.secondary).cgColor
    let surface: CALayer? = layer
    surface?.cornerRadius = 5
    surface?.borderWidth = 1
    surface?.borderColor = color.copy(alpha: selected ? 1 : 0.35)
    surface?.backgroundColor = color.copy(alpha: selected ? 0.13 : 0.09)
    let accessibility =
      number.map {
        let pane = String(localized: "Pane \($0)", locale: style.locale)
        return "\(pane), \(title)"
      } ?? title
    #if os(macOS)
      attributedTitle = next.label
      setAccessibilityLabel(accessibility)
      setAccessibilitySelected(selected)
      toolTip = title
    #else
      setAttributedTitle(next.label, for: .normal)
      accessibilityLabel = accessibility
      accessibilityTraits = selected ? [.button, .selected] : .button
    #endif
  }

  #if os(macOS)
    override func mouseDown(with event: NSEvent) {
      pressedAt = event.locationInWindow
      dragging = false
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
      pressedAt = nil
      dragging = false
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
