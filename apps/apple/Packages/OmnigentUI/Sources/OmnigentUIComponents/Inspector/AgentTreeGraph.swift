import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The spawn tree scrolls both ways. Never reopen the chat already on screen.
struct AgentTreeGraph {
  let state: AgentTreeState
  let open: (@MainActor (String) -> Void)?

  var openOtherAgent: (@MainActor (String) -> Void)? {
    guard let open else { return nil }
    let current = state.currentID
    return { id in if id != current { open(id) } }
  }

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    #if os(macOS)
      AgentGraphContent(self, in: context)
    #else
      MobileAgentGraph(state: state, open: openOtherAgent).makeView(in: context)
    #endif
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    #if os(macOS)
      (view as? AgentGraphContent)?.show(self, in: context)
    #else
      (view as? BoundControl<MobileAgentGraph>)?.apply(
        MobileAgentGraph(state: state, open: openOtherAgent), in: context)
    #endif
  }
}

#if os(macOS)
  private final class AgentGraphContent: NativeLayoutView {
    private let graph: BoundControl<MacAgentGraph>
    private let controls = NativeStack()
    private let material: ThemeBackdrop

    init(_ source: AgentTreeGraph, in context: NativeViewContext) {
      graph = MacAgentGraph(state: source.state, zoom: 1, open: source.openOtherAgent)
        .makeView(in: context)
      material = ThemeBackdrop(.glass(interactive: true), in: context, radius: Theme.Radius.small)
      super.init(frame: .zero)
      addSubview(graph)
      addSubview(controls)
      controls.backdrop = material
      setAccessibilityRole(.group)
      setAccessibilityLabel("Agents graph")
      setAccessibilityElement(true)
      addZoom("Zoom in", "plus.magnifyingglass", AgentGraphGeometry.Zoom.larger)
      addZoom("Zoom out", "minus.magnifyingglass", AgentGraphGeometry.Zoom.smaller)
      addZoom("Actual size", "1.magnifyingglass", { _ in 1 })
    }

    private func addZoom(
      _ title: String, _ symbol: String, _ adjust: @escaping (CGFloat) -> CGFloat
    ) {
      let button = ContentAction(
        title, symbol: symbol, iconOnly: true, in: graph.context.environment
      ) { [weak self] in
        guard let self else { return }
        let current = self.graph.configuration
        self.graph.apply(
          MacAgentGraph(state: current.state, zoom: adjust(current.zoom), open: current.open),
          in: self.graph.context.environment)
      }
      button.contentTintColor = .secondaryLabelColor
      controls.append(button, fixed: 28)
    }

    func show(_ source: AgentTreeGraph, in context: NativeViewContext) {
      graph.apply(
        MacAgentGraph(
          state: source.state, zoom: graph.configuration.zoom, open: source.openOtherAgent),
        in: context)
      material.configure(.glass(interactive: true), in: context, radius: Theme.Radius.small)
      for case let button as ContentAction in controls.subviews {
        button.isEnabled = context.isEnabled
      }
      requestLayout()
    }

    override func arrange(in rect: CGRect) {
      graph.place(in: rect)
      let inset = Theme.Spacing.small
      let left = graph.context.environment.isRightToLeft
      controls.place(
        in: CGRect(
          x: left ? inset : rect.maxX - 28 - inset, y: rect.maxY - 84 - inset,
          width: 28, height: 84))
    }
  }
#endif
