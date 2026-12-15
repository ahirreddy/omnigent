public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// A session's Terminal view, split into panes by a ``TerminalSplitState`` or showing the
/// agent's pane alone. Panes stay one flat list keyed by pane, so a split never rebuilds a live
/// terminal. Unfocused panes dim, as a Mac terminal's splits do.
public struct TerminalSplitView {
  let state: TerminalSplitState?
  let resize: @MainActor ([Int], Double) -> Void
  let updatePane: (NativeView, TerminalPaneKey, NativeViewContext) -> Void
  let pane: (TerminalPaneKey, NativeViewContext) -> NativeView

  /// Creates terminal panes with retained content and a live update callback.
  public init(
    state: TerminalSplitState?, resize: @escaping @MainActor ([Int], Double) -> Void,
    updatePane: @escaping (NativeView, TerminalPaneKey, NativeViewContext) -> Void = { _, _, _ in },
    pane: @escaping (TerminalPaneKey, NativeViewContext) -> NativeView
  ) {
    self.state = state
    self.resize = resize
    self.updatePane = updatePane
    self.pane = pane
  }

  /// Creates panes whose terminal views manage their own updates.
  public init(
    state: TerminalSplitState?, resize: @escaping @MainActor ([Int], Double) -> Void,
    pane: @escaping (TerminalPaneKey) -> NativeView
  ) {
    self.init(state: state, resize: resize) { key, _ in pane(key) }
  }

  /// Builds the pane region and its native divider controls.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = TerminalSplitSurface()
    view.show(self, in: context)
    return view
  }

  /// Adds and removes panes while retaining existing terminal views.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? TerminalSplitSurface)?.show(self, in: context)
  }

  static func identifier(_ key: TerminalPaneKey) -> String {
    switch key {
    case .agent: "terminal-pane-agent"
    case .shell(let id): "terminal-pane-\(id)"
    }
  }
}

private final class TerminalSplitSurface: NativeLayoutView {
  private let dividers = WorkspaceDividerLayer()
  private let content = TerminalPaneContainer()
  private var model: TerminalSplitView?
  private var context = NativeViewContext()
  private var panes: [TerminalPaneKey: TerminalPaneSlot] = [:]
  private var preview: TerminalSplitLayout?

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(content)
    addSubview(dividers)
  }

  func show(_ next: TerminalSplitView, in context: NativeViewContext) {
    if model?.state != next.state { preview = nil }
    model = next
    self.context = context
    let layout = next.state?.layout ?? .pane(.agent)
    let keys = layout.keys
    for (key, slot) in panes where !keys.contains(key) {
      slot.removeFromSuperview()
      panes.removeValue(forKey: key)
    }
    for key in keys {
      let slot = panes[key] ?? TerminalPaneSlot()
      var environment = context
      environment.presentationAnchor = slot
      if let view = slot.terminal {
        next.updatePane(view, key, environment)
      } else {
        panes[key] = slot
        content.addSubview(slot)
        slot.identify(TerminalSplitView.identifier(key))
        slot.mount(next.pane(key, environment))
      }
      slot.showFocus(key == (next.state?.focused ?? .agent), dark: context.isDark)
    }
    updateDividers()
    requestLayout()
  }

  private func updateDividers() {
    let controls = model?.state.map { state in
      WorkspacePaneDividers(
        layout: .terminal(preview ?? state.layout), source: .terminal(state.layout),
        drag: { [weak self] path, ratio in
          self?.setPreview(state.layout.resizing(at: path, to: ratio))
        },
        commit: { [weak self] path, ratio in
          self?.setPreview(nil)
          self?.model?.resize(path, ratio)
        })
    }
    dividers.show(controls, in: context) { [weak self] in self?.setPreview(nil) }
  }

  private func setPreview(_ layout: TerminalSplitLayout?) {
    guard preview != layout else { return }
    preview = layout
    updateDividers()
    requestLayout()
  }

  override func arrange(in rect: CGRect) {
    content.place(in: rect)
    dividers.place(in: rect)
    let layout = preview ?? model?.state?.layout ?? .pane(.agent)
    for pane in layout.geometry(in: content.bounds).panes {
      panes[pane.key]?.place(in: pane.frame)
    }
  }
}

private final class TerminalPaneContainer: NativeLayoutView {
  override func arrange(in rect: CGRect) {}
}

private final class TerminalPaneSlot: NativeLayoutView {
  private(set) var terminal: NativeView?
  private let dimmer = TerminalPaneShade()

  func mount(_ view: NativeView) {
    terminal = view
    clipsToBounds = true
    addSubview(view)
    addSubview(dimmer)
  }

  func showFocus(_ focused: Bool, dark: Bool) {
    dimmer.isHidden = focused
    #if os(macOS)
      dimmer.wantsLayer = true
      dimmer.layer?.backgroundColor = NSColor(white: dark ? 0.04 : 1, alpha: 0.35).cgColor
    #else
      dimmer.backgroundColor = UIColor(white: dark ? 0.04 : 1, alpha: 0.35)
      dimmer.isUserInteractionEnabled = false
    #endif
  }
}

private final class TerminalPaneShade: NativeView {
  #if os(macOS)
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  #endif
}
