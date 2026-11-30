public import SwiftUI

/// A live map for arranging the panes of a workspace or a session grid.
public struct PaneArrangerButton: View {
  let layout: PaneLayout<String>
  let focused: String
  let title: (String) -> String
  let select: (String) -> Void
  let apply: (PaneLayout<String>, String) -> Void
  let split: ((String, TerminalSplitAxis) -> Void)?
  let available: [TabItemState]
  let insert: ((String, String, TabPaneEdge) -> Void)?
  let hide: ((String) -> Void)?
  let closeLabel: LocalizedStringKey
  let closeTab: ((String) -> Void)?
  @State private var presented = false
  @State private var afterDismiss: (() -> Void)?

  /// Create the layout control for the panes currently visible.
  public init(
    layout: PaneLayout<String>, focused: String, title: @escaping (String) -> String,
    select: @escaping (String) -> Void, apply: @escaping (PaneLayout<String>, String) -> Void,
    split: ((String, TerminalSplitAxis) -> Void)? = nil, available: [TabItemState] = [],
    insert: ((String, String, TabPaneEdge) -> Void)? = nil, hide: ((String) -> Void)? = nil,
    closeLabel: LocalizedStringKey = "Close Tab", closeTab: ((String) -> Void)? = nil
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
    self.closeLabel = closeLabel
    self.closeTab = closeTab
  }

  /// The toolbar entry to the live layout editor.
  public var body: some View {
    Button("Layout", systemImage: "rectangle.3.group") { presented = true }
      .buttonStyle(.borderless)
      .help("Arrange Panes")
      .accessibilityIdentifier("arrange-panes")
      .sheet(
        isPresented: $presented,
        onDismiss: {
          let action = afterDismiss
          afterDismiss = nil
          action?()
        }, content: { editor })
  }

  private var editor: some View {
    PaneLayoutEditor(
      layout: layout, focused: focused, title: title, select: select, apply: apply,
      split: split, available: available, insert: insert, hide: hide, closeLabel: closeLabel,
      closeTab: closeTab.map { close in
        { id in
          // The tab can need a confirmation sheet of its own.
          afterDismiss = { close(id) }
          presented = false
        }
      }
    )
    #if os(macOS)
      .frame(width: 530, height: 445)
    #endif
  }
}

private struct PaneLayoutEditor: View {
  let layout: PaneLayout<String>
  let focused: String
  let title: (String) -> String
  let select: (String) -> Void
  let apply: (PaneLayout<String>, String) -> Void
  let split: ((String, TerminalSplitAxis) -> Void)?
  let available: [TabItemState]
  let insert: ((String, String, TabPaneEdge) -> Void)?
  let hide: ((String) -> Void)?
  let closeLabel: LocalizedStringKey
  let closeTab: ((String) -> Void)?
  @Environment(\.dismiss) private var dismiss
  @State private var partner: String?
  @State private var moveSource: String?
  @State private var placement: TabPaneEdge?

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text("Arrange Panes").font(.title2.bold())
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
      }
      if layout.keys.count > 1 {
        HStack {
          ForEach(PaneArrangement.allCases, id: \.self) { preset in
            if preset != .grid || layout.keys.count > 2 {
              Button(preset.rawValue, systemImage: preset.symbol) {
                moveSource = nil
                apply(layout.arranged(preset), focused)
              }
              .accessibilityIdentifier("arrange-preset-\(preset.rawValue)")
            }
          }
        }
      }
      PaneArrangementPreview(
        layout: layout, focused: moveSource ?? focused, title: title,
        select: choose, move: move
      )
      .frame(minHeight: 110, maxHeight: .infinity)
      if let source = moveSource {
        Picker("Move \(title(source))", selection: $placement) {
          Text("Swap positions").tag(nil as TabPaneEdge?)
          ForEach(TabPaneEdge.allCases, id: \.self) { edge in
            Text(edge.label).tag(Optional(edge))
          }
        }
        HStack {
          Text("Choose a destination pane in the layout.").font(.callout)
          Spacer()
          Button("Cancel Move") { moveSource = nil }
        }
      } else {
        HStack {
          Text(title(focused)).font(.headline).lineLimit(1).help(title(focused))
          Spacer()
          if layout.keys.count > 1 {
            Button("Move or Swap…") {
              placement = nil
              moveSource = focused
            }
            if let hide {
              Button("Hide Pane") { hide(focused) }
                .help("Keep this tab open in the tab strip")
            }
          }
          if let closeTab {
            Button(closeLabel) { closeTab(focused) }
              .help(title(focused))
              .accessibilityIdentifier("arrange-close-pane")
          }
        }
        if let split {
          Divider()
          if !available.isEmpty, insert != nil {
            Picker("Open in split", selection: $partner) {
              Text("New Tab").tag(nil as String?)
              ForEach(available) { tab in Text(tab.displayTitle).tag(Optional(tab.id)) }
            }
            .pickerStyle(.menu)
          }
          HStack {
            Button("Split Right", systemImage: "rectangle.split.2x1") { add(.right, split: split) }
            Button("Split Down", systemImage: "rectangle.split.1x2") { add(.below, split: split) }
          }
        }
      }
    }
    .buttonStyle(.bordered)
    .padding(20)
    .onChange(of: layout.keys) { _, keys in
      if let moveSource, !keys.contains(moveSource) { self.moveSource = nil }
    }
    .onChange(of: available.map(\.id)) { _, ids in
      if let partner, !ids.contains(partner) { self.partner = nil }
    }
  }

  private func add(_ edge: TabPaneEdge, split: (String, TerminalSplitAxis) -> Void) {
    if let partner, available.contains(where: { $0.id == partner }), let insert {
      insert(partner, focused, edge)
    } else {
      split(focused, edge.axis)
    }
    partner = nil
  }

  private func choose(_ id: String) {
    if let source = moveSource {
      if source != id { move(source, id, placement) }
    } else {
      select(id)
    }
  }

  private func move(_ source: String, _ target: String, _ edge: TabPaneEdge?) {
    moveSource = nil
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
      let numbers = layout.paneNumbers
      let panes = layout.geometry(in: CGRect(origin: .zero, size: proxy.size)).panes
      ZStack(alignment: .topLeading) {
        ForEach(panes, id: \.key) { pane in
          let selected = pane.key == focused
          Button {
            select(pane.key)
          } label: {
            HStack(spacing: 5) {
              if let number = numbers[pane.key] { PaneNumberBadge(number) }
              Text(title(pane.key))
                .font(.callout.weight(selected ? .semibold : .regular))
                .lineLimit(2)
            }
            .padding(4)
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
        highlight = hit.highlight
      }
      .onEnded { value in
        highlight = nil
        guard let hit = TabTileDrop.find(in: layout, size: size, at: value.location),
          hit.id != source
        else { return }
        move(source, hit.id, hit.isCenter ? nil : hit.edge)
      }
  }
}
