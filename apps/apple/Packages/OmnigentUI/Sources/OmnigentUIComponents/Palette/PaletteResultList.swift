import SwiftUI

struct PaletteResultList: View {
  let sections: [PaletteSection]
  let query: String
  let quickPick: Bool
  let selection: String?
  let status: PaletteSearchStatus?
  let highlighted: (PaletteEntry) -> (title: AttributedString, detail: AttributedString)
  let activate: (PaletteEntry) -> Void

  var body: some View {
    #if os(iOS)
      MobilePaletteResults(content: self)
    #else
      ScrollViewReader { proxy in
        List {
          ForEach(sections) { section in
            Section(section.title) {
              ForEach(section.entries) { row($0) }
            }
          }
          status
        }
        .listStyle(.plain).scrollContentBackground(.hidden)
        .onChange(of: selection) { _, id in if let id { proxy.scrollTo(id) } }
      }
    #endif
  }

  #if !os(iOS)
    private func row(_ entry: PaletteEntry) -> some View {
      Button {
        activate(entry)
      } label: {
        result(entry)
      }
      .buttonStyle(.plain)
      .disabled(!entry.isEnabled)
      .listRowBackground(
        Rectangle().fill(ThemeColor.selection.opacity(selection == entry.id ? 1 : 0))
      )
      .accessibilityIdentifier("palette-result-\(entry.id)")
      .id(entry.id)
    }

    private func result(_ entry: PaletteEntry) -> some View {
      let text = highlighted(entry)
      return HStack(spacing: Theme.Spacing.medium) {
        Image(systemName: entry.symbol).frame(width: 24).accessibilityHidden(true)
        VStack(alignment: .leading, spacing: Theme.Spacing.tiny) {
          Text(text.title).font(Theme.Typography.label)
          if let breadcrumb = entry.breadcrumb { PaletteBreadcrumbLine(breadcrumb: breadcrumb) }
          Text(text.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
        Spacer()
        Text(entry.shortcut).font(.caption.monospaced()).foregroundStyle(.secondary)
      }
      .padding(.vertical, Theme.Spacing.small)
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
    }

  #endif
}
