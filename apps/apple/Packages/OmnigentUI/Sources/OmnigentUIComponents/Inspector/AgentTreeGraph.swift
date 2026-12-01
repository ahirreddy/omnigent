import SwiftUI

/// The spawn tree as a top-down graph (web `SubagentsGraphView`): a card per agent, tinted by
/// where it stands, linked to the agent that started it. Scrolls both ways, with zoom controls.
struct AgentTreeGraph: View {
  let state: AgentTreeState
  let open: (@MainActor (String) -> Void)?
  #if os(macOS)
    @State private var zoom: CGFloat = 1
  #endif

  var body: some View {
    #if os(macOS)
      MacAgentGraph(state: state, zoom: zoom, open: openOtherAgent)
        .overlay(alignment: .bottomTrailing) { zoomControls }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Agents graph")
    #else
      MobileAgentGraph(state: state, open: openOtherAgent)
    #endif
  }

  private var openOtherAgent: (@MainActor (String) -> Void)? {
    guard let open else { return nil }
    let current = state.currentID
    return { id in if id != current { open(id) } }
  }

  #if os(macOS)
    private var zoomControls: some View {
      VStack(spacing: 0) {
        zoomButton("Zoom in", symbol: "plus.magnifyingglass") {
          zoom = AgentGraphGeometry.Zoom.larger(zoom)
        }
        zoomButton("Zoom out", symbol: "minus.magnifyingglass") {
          zoom = AgentGraphGeometry.Zoom.smaller(zoom)
        }
        zoomButton("Actual size", symbol: "1.magnifyingglass") { zoom = 1 }
      }
      .glassSurface(in: RoundedRectangle(cornerRadius: Theme.Radius.small), isInteractive: true)
      .padding(Theme.Spacing.small)
    }

    private func zoomButton(_ title: String, symbol: String, action: @escaping () -> Void)
      -> some View
    {
      Button(action: action) {
        Image(systemName: symbol)
          .frame(width: 28, height: 28)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .foregroundStyle(.secondary)
      .help(title)
      .accessibilityLabel(title)
    }
  #endif
}
