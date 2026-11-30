public import SwiftUI

/// A live map for arranging the panes of a workspace or a session grid.
public struct PaneArrangerButton: View {
  let layout: PaneLayout<String>
  let focused: String
  let title: (String) -> String
  let select: (String) -> Void
  let apply: (PaneLayout<String>, String) -> Void
  let split: ((String, TerminalSplitAxis) -> Void)?
  @State private var presented = false

  /// Create the layout control for the panes currently visible.
  public init(
    layout: PaneLayout<String>, focused: String, title: @escaping (String) -> String,
    select: @escaping (String) -> Void, apply: @escaping (PaneLayout<String>, String) -> Void,
    split: ((String, TerminalSplitAxis) -> Void)? = nil
  ) {
    self.layout = layout
    self.focused = focused
    self.title = title
    self.select = select
    self.apply = apply
    self.split = split
  }

  /// The button and its arrangement popover.
  public var body: some View {
    Button("Arrange Panes", systemImage: "rectangle.3.group") { presented.toggle() }
      .labelStyle(.iconOnly)
      .buttonStyle(.borderless)
      .help("Arrange Panes")
      .accessibilityIdentifier("arrange-panes")
      .popover(isPresented: $presented) { controls }
  }

  private var controls: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Arrange Panes").font(.headline)
      if layout.keys.count > 1 {
        HStack {
          ForEach(PaneArrangement.allCases, id: \.self) { preset in
            if preset != .grid || layout.keys.count > 2 {
              Button(preset.rawValue, systemImage: preset.symbol) {
                apply(layout.arranged(preset), focused)
              }
              .accessibilityIdentifier("arrange-preset-\(preset.rawValue)")
            }
          }
        }
      }
      PaneArrangementPreview(
        layout: layout, focused: focused, title: title, select: select, move: move
      )
      .frame(height: 168)
      if layout.keys.count > 1 {
        Text("Drag to an edge to split, or to the center to swap.")
          .font(.caption).foregroundStyle(.secondary)
      }
      HStack {
        if let split {
          Button("Split Right", systemImage: "rectangle.split.2x1") { split(focused, .columns) }
          Button("Split Down", systemImage: "rectangle.split.1x2") { split(focused, .rows) }
        }
        if layout.keys.count > 1 {
          Menu("Move Pane") {
            ForEach(layout.keys.filter { $0 != focused }, id: \.self) { target in
              Menu(title(target)) {
                Button("Swap Positions") { move(focused, target, nil) }
                ForEach(TabPaneEdge.allCases, id: \.self) { edge in
                  Button(edge.label) { move(focused, target, edge) }
                }
              }
            }
          }
          .fixedSize()
        }
      }
    }
    .buttonStyle(.bordered)
    .controlSize(.small)
    .padding()
    .frame(width: 350)
  }

  private func move(_ source: String, _ target: String, _ edge: TabPaneEdge?) {
    apply(layout.moving(source, to: target, edge: edge), source)
  }
}

private struct PaneArrangementPreview: View {
  let layout: PaneLayout<String>
  let focused: String
  let title: (String) -> String
  let select: (String) -> Void
  let move: (String, String, TabPaneEdge?) -> Void
  @Namespace private var space
  @State private var highlight: CGRect?

  var body: some View {
    GeometryReader { proxy in
      let panes = layout.geometry(in: CGRect(origin: .zero, size: proxy.size)).panes
      ZStack(alignment: .topLeading) {
        ForEach(panes, id: \.key) { pane in
          let selected = pane.key == focused
          Button {
            select(pane.key)
          } label: {
            Text(title(pane.key))
              .font(.caption.weight(selected ? .semibold : .regular))
              .lineLimit(2).padding(4)
              .frame(maxWidth: .infinity, maxHeight: .infinity)
              .background(
                selected ? Color.accentColor.opacity(0.13) : Color.secondary.opacity(0.09)
              )
              .clipShape(RoundedRectangle(cornerRadius: 5))
              .overlay {
                RoundedRectangle(cornerRadius: 5)
                  .strokeBorder(selected ? Color.accentColor : .secondary.opacity(0.35))
              }
          }
          .buttonStyle(.plain).padding(2)
          .frame(width: pane.frame.width, height: pane.frame.height)
          .accessibilityAddTraits(selected ? .isSelected : [])
          .accessibilityIdentifier("arrange-pane-\(pane.key)")
          .simultaneousGesture(drag(pane.key, in: proxy.size))
          .position(x: pane.frame.midX, y: pane.frame.midY)
        }
        if let highlight {
          RoundedRectangle(cornerRadius: 5)
            .fill(Color.accentColor.opacity(0.26))
            .frame(width: highlight.width, height: highlight.height)
            .position(x: highlight.midX, y: highlight.midY)
            .allowsHitTesting(false).accessibilityHidden(true)
        }
      }
      .coordinateSpace(.named(space))
    }
  }

  private func drag(_ source: String, in size: CGSize) -> some Gesture {
    DragGesture(minimumDistance: 4, coordinateSpace: .named(space))
      .onChanged { value in
        guard let hit = TabTileDrop.find(in: layout, size: size, at: value.location),
          hit.id != source
        else {
          highlight = nil
          return
        }
        highlight = hit.targetsCenter(value.location) ? hit.paneFrame : hit.preview
      }
      .onEnded { value in
        highlight = nil
        guard let hit = TabTileDrop.find(in: layout, size: size, at: value.location),
          hit.id != source
        else { return }
        move(source, hit.id, hit.targetsCenter(value.location) ? nil : hit.edge)
      }
  }
}
