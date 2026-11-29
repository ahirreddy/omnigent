import Foundation
public import SwiftUI

/// An action a visible page contributes to QuickPick, using the handler from its own control.
public struct PagePaletteAction {
  let id: String
  let title: String
  let symbol: String
  let detail: String
  let keywords: [String]
  let isEnabled: Bool
  let run: @MainActor () -> Void

  /// Creates an action with a stable identifier within its page.
  public init(
    _ id: String, _ title: String, symbol: String, detail: String = "", keywords: [String] = [],
    enabled: Bool = true, run: @escaping @MainActor () -> Void
  ) {
    self.id = id
    self.title = title
    self.symbol = symbol
    self.detail = detail
    self.keywords = keywords
    isEnabled = enabled
    self.run = run
  }

  func entry(source: UUID, session: String? = nil) -> PaletteEntry {
    PaletteEntry(
      id: "page-\(source)-\(id)", title: title, detail: detail, symbol: symbol,
      isEnabled: isEnabled, keywords: keywords,
      target: session.map { .sessionCommand(source: source, session: $0, id: id) }
        ?? .pageCommand(source: source, id: id))
  }
}

/// Holds the latest view's handlers. Only an open palette asks for its list.
final class PagePaletteSource: Equatable {
  let id = UUID()
  var actions: @MainActor () -> [PagePaletteAction] = { [] }

  var sessionActions: (@MainActor (String) -> [PagePaletteAction])?

  nonisolated static func == (lhs: PagePaletteSource, rhs: PagePaletteSource) -> Bool {
    lhs === rhs
  }
}

enum PagePalettePreference: PreferenceKey {
  static let defaultValue: [PagePaletteSource] = []
  static func reduce(value: inout [PagePaletteSource], nextValue: () -> [PagePaletteSource]) {
    value += nextValue()
  }
}

/// The sources physically mounted in this window. A closed or hidden page loses its actions.
final class PagePaletteSources {
  var visible: [PagePaletteSource] = []

  func entries(for state: PaletteViewState) -> [PaletteEntry] {
    guard state.quickPickAvailable, state.usesFuzzySearch else { return [] }
    return visible.flatMap { source in source.actions().map { $0.entry(source: source.id) } }
  }

  func sessionEntries(_ session: String, state: PaletteViewState) -> [PaletteEntry] {
    guard state.quickPickAvailable, state.usesFuzzySearch else { return [] }
    return visible.flatMap { source in
      (source.sessionActions?(session) ?? []).map { $0.entry(source: source.id, session: session) }
    }
  }

  /// Resolve again after the sheet closes, in case the row, its permission or its target changed.
  func perform(source: UUID, id: String, state: PaletteViewState, session: String? = nil) {
    guard state.quickPickAvailable, state.usesFuzzySearch,
      let provider = visible.first(where: { $0.id == source })
    else { return }
    let offered = session.map { provider.sessionActions?($0) ?? [] } ?? provider.actions()
    guard let action = offered.first(where: { $0.id == id }),
      action.isEnabled
    else { return }
    action.run()
  }
}

extension View {
  /// Offers the page's actions while it is the visible, focused pane.
  public func pagePaletteActions(_ actions: @escaping @MainActor () -> [PagePaletteAction])
    -> some View
  {
    modifier(PagePalettePublisher(actions: actions))
  }

  func sessionPaletteSource(_ actions: @escaping @MainActor (String) -> [PagePaletteAction])
    -> some View
  {
    modifier(PagePalettePublisher(actions: { [] }, sessionActions: actions))
  }
}

private struct PagePalettePublisher: ViewModifier {
  let actions: @MainActor () -> [PagePaletteAction]
  var sessionActions: (@MainActor (String) -> [PagePaletteAction])?
  @State private var source = PagePaletteSource()
  @Environment(\.isTabContentHidden) private var isHidden
  @Environment(\.isActiveTabPane) private var isActivePane

  func body(content: Content) -> some View {
    source.actions = actions
    source.sessionActions = sessionActions
    let visible = !isHidden && isActivePane
    return content.transformPreference(PagePalettePreference.self) { sources in
      if visible { sources.append(source) }
    }
  }
}
