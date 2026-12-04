import Foundation

struct PaletteEmptyState: Equatable {
  let title: String
  let detail: String?
  let symbol: String
}

/// Shared presentation and actions for the native command palette.
struct PaletteSurface {
  let searchField: SearchField
  let list: PaletteResultList
  let scope: PaletteScope?
  let contextTitle: String
  let unavailableAction: String?
  let empty: PaletteEmptyState?
  let back: (() -> Void)?
  let dismiss: () -> Void
  let changeScope: (PaletteScope) -> Void
  let showActions: (() -> Void)?
  let locale: Locale

  var keyHelp: String {
    back == nil
      ? String(localized: "↑ ↓  Navigate     Return  Open     Esc  Close", locale: locale)
      : String(localized: "↑ ↓  Navigate     Return  Open     Esc  Back", locale: locale)
  }

  var actionsTitle: String { String(localized: "Show actions  ⌘↵", locale: locale) }
  var shortcut: String { "⌘K" }
}
