public import SwiftUI

/// A session's Terminal view, split into panes by a ``TerminalSplitState`` or showing the
/// agent's pane alone. Panes stay one flat list keyed by pane, so a split never rebuilds a live
/// terminal. Unfocused panes dim, as a Mac terminal's splits do.
public struct TerminalSplitView<Pane: View>: View {
  private let state: TerminalSplitState?
  private let resize: @MainActor ([Int], Double) -> Void
  private let pane: (TerminalPaneKey) -> Pane
  @State private var drag: Drag?
  @Environment(\.colorScheme) private var colorScheme

  private struct Drag: Equatable {
    var path: [Int]
    var ratio: Double
  }

  /// Creates the view.
  /// - Parameters:
  ///   - state: The split; `nil` shows the agent's pane alone.
  ///   - resize: Saves a divider's new ratio when a drag ends or an adjustment steps it.
  ///   - pane: A pane's content.
  public init(
    state: TerminalSplitState?, resize: @escaping @MainActor ([Int], Double) -> Void,
    @ViewBuilder pane: @escaping (TerminalPaneKey) -> Pane
  ) {
    self.state = state
    self.resize = resize
    self.pane = pane
  }

  /// The panes and their dividers.
  public var body: some View {
    GeometryReader { proxy in
      let geometry = layout.geometry(in: CGRect(origin: .zero, size: proxy.size))
      ZStack(alignment: .topLeading) {
        ForEach(geometry.panes, id: \.key) { placed in
          pane(placed.key)
            .overlay {
              if let state, placed.key != state.focused { unfocusedFill.allowsHitTesting(false) }
            }
            .accessibilityIdentifier(Self.identifier(placed.key))
            .frame(width: placed.frame.width, height: placed.frame.height)
            .position(x: placed.frame.midX, y: placed.frame.midY)
        }
      }
    }
    .overlay {
      if let state {
        workspaceDividerOverlay(.terminal(layout), source: .terminal(state.layout)) { path, ratio in
          drag = Drag(path: path, ratio: ratio)
        } commit: { path, ratio in
          drag = nil
          resize(path, ratio)
        } cancel: {
          drag = nil
        }
      }
    }
    .onChange(of: state) { drag = nil }
  }

  /// The tree shown: the saved one with a divider's drag applied, or the agent's pane alone.
  private var layout: TerminalSplitLayout {
    guard let state else { return .pane(.agent) }
    guard let drag else { return state.layout }
    return state.layout.resizing(at: drag.path, to: drag.ratio)
  }

  /// The terminal's own background over an unfocused pane, as Ghostty's unfocused splits.
  private var unfocusedFill: some View {
    Color(white: colorScheme == .dark ? 0.04 : 1).opacity(0.35)
  }

  static func identifier(_ key: TerminalPaneKey) -> String {
    switch key {
    case .agent: "terminal-pane-agent"
    case .shell(let id): "terminal-pane-\(id)"
    }
  }
}
