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
  let closeTitle: LocalizedStringResource
  private var legacyCloseLabel: LocalizedStringKey?
  let closeTab: ((String) -> Void)?
  @State private var presented = false
  @State private var afterDismiss: (() -> Void)?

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

  /// Create the layout control with a SwiftUI-localized close command.
  public init(
    layout: PaneLayout<String>, focused: String, title: @escaping (String) -> String,
    select: @escaping (String) -> Void, apply: @escaping (PaneLayout<String>, String) -> Void,
    split: ((String, TerminalSplitAxis) -> Void)? = nil, available: [TabItemState] = [],
    insert: ((String, String, TabPaneEdge) -> Void)? = nil, hide: ((String) -> Void)? = nil,
    closeLabel: LocalizedStringKey, closeTab: ((String) -> Void)? = nil
  ) {
    self.init(
      layout: layout, focused: focused, title: title, select: select, apply: apply,
      split: split, available: available, insert: insert, hide: hide, closeTab: closeTab)
    legacyCloseLabel = closeLabel
  }

  /// The toolbar entry to the live layout editor.
  public var body: some View {
    #if os(macOS)
      if legacyCloseLabel == nil {
        entry.background {
          if presented {
            MacPaneEditorSheet(source: self, dismissed: { presented = false })
              .frame(width: 0, height: 0)
          }
        }
      } else {
        sceneEntry
      }
    #else
      sceneEntry
    #endif
  }

  private var entry: some View {
    Button("Layout", systemImage: "rectangle.3.group") { presented = true }
      .buttonStyle(.borderless)
      .help("Arrange Panes")
      .accessibilityIdentifier("arrange-panes")
  }

  private var sceneEntry: some View {
    entry
      .sheet(
        isPresented: $presented,
        onDismiss: {
          let action = afterDismiss
          afterDismiss = nil
          action?()
        }, content: { editor })
  }

  @ViewBuilder private var editor: some View {
    #if os(iOS)
      if let legacyCloseLabel {
        swiftUIEditor(closeLabel: Text(legacyCloseLabel))
      } else {
        MobilePaneLayoutEditor(
          source: self, dismiss: { presented = false }, close: deferredClose)
      }
    #else
      swiftUIEditor(closeLabel: legacyCloseLabel.map { Text($0) } ?? Text(closeTitle))
        .frame(width: 530, height: 445)
    #endif
  }

  private func swiftUIEditor(closeLabel: Text) -> some View {
    PaneLayoutEditor(
      layout: layout, focused: focused, title: title, select: select, apply: apply,
      split: split, available: available, insert: insert, hide: hide, closeLabel: closeLabel,
      closeTab: deferredClose)
  }

  private var deferredClose: ((String) -> Void)? {
    closeTab.map { close in
      { id in
        // The tab can need a confirmation sheet of its own.
        afterDismiss = { close(id) }
        presented = false
      }
    }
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
  let closeLabel: Text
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
            Button(action: { closeTab(focused) }, label: { closeLabel })
              .help(title(focused))
              .accessibilityIdentifier("arrange-close-pane")
          }
        }
        if let split {
          Divider()
          if !available.isEmpty, insert != nil {
            #if os(iOS)
              MobilePanePartnerMenu(available: available, selection: $partner)
            #else
              Picker("Open in split", selection: $partner) {
                Text("New Tab").tag(nil as String?)
                ForEach(available) { tab in Text(tab.displayTitle).tag(Optional(tab.id)) }
              }
              .pickerStyle(.menu)
            #endif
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
    .onChange(of: partner.map { id in available.contains { $0.id == id } } ?? true) { _, valid in
      if !valid { partner = nil }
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
