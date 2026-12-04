import SwiftUI

@Observable
final class PaletteCursor {
  var id: String?

  func move(forward: Bool, in results: [PaletteEntry]) {
    let selected = id
    let current = results.firstIndex { $0.id == selected && $0.isEnabled }
    let next: PaletteEntry?
    if forward {
      let start = current.map { $0 + 1 } ?? results.startIndex
      next = results[start...].first(where: \.isEnabled)
    } else {
      let end = current ?? results.endIndex
      next = results[..<end].last(where: \.isEnabled)
    }
    id = next?.id ?? current.map { results[$0].id }
  }
}

/// Observe the highlight only in the table and action hint, so key repeats reuse the ranked rows.
struct PaletteHighlight<Content: View>: View {
  let cursor: PaletteCursor
  @ViewBuilder let content: (String?) -> Content

  var body: some View { content(cursor.id) }
}
