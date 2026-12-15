import Foundation

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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
  let switchRecent: ((Int) -> Void)?

  func handle(_ input: String, modifiers: ShortcutModifiers) -> Bool {
    if modifiers.isEmpty {
      if input == ShortcutKey.escape.input {
        return searchField.escape?() ?? false
      }
      guard input == ShortcutKey.upArrow.input || input == ShortcutKey.downArrow.input else {
        return false
      }
      searchField.moveSelection?(input == ShortcutKey.downArrow.input)
      return true
    }
    if modifiers == .control, let switchRecent, input == "[" || input == "]" {
      switchRecent(input == "]" ? 1 : -1)
      return true
    }
    guard input == ShortcutKey.return.input, modifiers == .command || modifiers == .control,
      let show = showActions
    else { return false }
    show()
    return true
  }

  var keyHelp: String {
    back == nil
      ? String(localized: "↑ ↓  Navigate     Return  Open     Esc  Close", locale: locale)
      : String(localized: "↑ ↓  Navigate     Return  Open     Esc  Back", locale: locale)
  }

  var actionsTitle: String { String(localized: "Show actions  ⌘↵", locale: locale) }
  var shortcut: String { "⌘K" }
}
