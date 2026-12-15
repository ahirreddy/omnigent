import OmnigentPlatform

#if os(macOS)
  import AppKit
  typealias PanePreviewViewBase = NSView
#else
  import UIKit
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
