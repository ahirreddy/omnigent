#if os(iOS)
  import UIKit

  extension FileCitationMenu {
    /// Resolve selections in the same UTF-16 coordinates used to build the native document.
    static func selection(
      _ range: NSRange, in citations: [(range: NSRange, path: String)],
      copy: @escaping @MainActor (String) -> Void, suggestions: [UIMenuElement]
    ) -> UIMenu? {
      guard range.length > 0,
        let path = citations.first(where: { NSIntersectionRange($0.range, range) == range })?.path
      else { return nil }
      var children = Array(suggestions.prefix(1))
      children.append(UIMenu(options: .displayInline, children: [action { copy(path) }]))
      children += suggestions.dropFirst()
      return UIMenu(children: children)
    }
  }
#endif
