import SwiftUI

/// The same one-to-six row and column choices as the document editor's Insert Table grid.
struct MarkdownTablePicker: View {
  let insert: (Int, Int) -> Void
  @State private var open = false
  @State private var hoveredRows = 0
  @State private var hoveredColumns = 0

  var body: some View {
    Button("Insert Table", systemImage: "tablecells") { open = true }
      .labelStyle(.iconOnly).buttonStyle(.borderless)
      .help("Insert table")
      .accessibilityIdentifier("workspace.editor.insertTable")
      .popover(isPresented: $open) {
        VStack(alignment: .leading) {
          Text(hoveredRows == 0 ? "Insert Table" : "\(hoveredRows) × \(hoveredColumns) table")
            .font(.caption)
          Grid(horizontalSpacing: 2, verticalSpacing: 2) {
            ForEach(MarkdownTableSource.sizes, id: \.self) { rows in
              GridRow {
                ForEach(MarkdownTableSource.sizes, id: \.self) { columns in
                  let selected = rows <= hoveredRows && columns <= hoveredColumns
                  Button {
                    open = false
                    insert(rows, columns)
                  } label: {
                    RoundedRectangle(cornerRadius: 3)
                      .fill(
                        selected ? Color.accentColor.opacity(0.3) : Color.secondary.opacity(0.12)
                      )
                      .overlay { RoundedRectangle(cornerRadius: 3).stroke(.secondary) }
                      .frame(width: 23, height: 23).contentShape(.rect)
                  }
                  .buttonStyle(.plain)
                  .accessibilityLabel("Insert \(rows) by \(columns) table")
                  .onHover {
                    if $0 {
                      hoveredRows = rows
                      hoveredColumns = columns
                    }
                  }
                }
              }
            }
          }
        }
        .padding(10)
        .onDisappear {
          hoveredRows = 0
          hoveredColumns = 0
        }
      }
  }
}
