import Foundation
import SwiftUI

/// What the palette's server search is asked: the query, how many matches, and which attempt
/// (Retry searches the same query again).
nonisolated struct PaletteSearchRequest: Hashable {
  let query: String
  let limit: Int
  let attempt: Int
}

/// Presentation and actions for the server search row in both native palettes.
struct PaletteSearchStatus {
  enum Content: Equatable {
    case searching
    case failure(String)
    case more

    var message: String? {
      switch self {
      case .searching: String(localized: "Searching…")
      case .failure: String(localized: "Couldn’t load sessions.")
      case .more: nil
      }
    }

    var failure: String? {
      if case .failure(let detail) = self { detail } else { nil }
    }

    var button: (title: String, identifier: String)? {
      switch self {
      case .searching: nil
      case .failure: (String(localized: "Retry"), "palette-search-retry")
      case .more: (String(localized: "Show more"), "palette-show-more")
      }
    }
  }

  let content: Content
  var action: (() -> Void)?
}

extension PaletteSearch {
  /// `title` with the query's match in bold: the first case- and diacritic-insensitive
  /// occurrence, as the web's palette marks it.
  /// - Parameters:
  ///   - title: The result's title.
  ///   - query: The typed text.
  /// - Returns: The title, emphasized where it matches.
  nonisolated static func highlighted(_ title: String, query: String) -> AttributedString {
    var text = AttributedString(title)
    let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !needle.isEmpty,
      let range = title.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]),
      let attributed = Range(range, in: text)
    else { return text }
    text[attributed].inlinePresentationIntent = .stronglyEmphasized
    return text
  }
}
