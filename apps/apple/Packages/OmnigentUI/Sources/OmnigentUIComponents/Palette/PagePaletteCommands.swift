import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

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

/// The sources physically mounted in this window. A closed or hidden page loses its actions.
final class PagePaletteSources {
  private var providers: [PagePaletteSource] = []
  private var pages: [Page] = []
  var windowSessions: PagePaletteSource?

  private struct Page {
    weak var view: NativeView?
    let source: PagePaletteSource

    var isVisible: Bool {
      #if os(macOS)
        guard let view, unsafe view.window != nil else { return false }
        return !view.isHiddenOrHasHiddenAncestor
      #else
        guard view?.window != nil else { return false }
        var ancestor = view
        while let current = ancestor {
          if current.isHidden || current.alpha == 0 { return false }
          ancestor = current.superview
        }
        return true
      #endif
    }
  }

  var visible: [PagePaletteSource] {
    get {
      pages.removeAll { $0.view == nil }
      return providers + pages.filter(\.isVisible).map(\.source)
        + [windowSessions].compactMap { $0 }
    }
    set { providers = newValue }
  }

  func update(_ view: NativeView, actions: (@MainActor () -> [PagePaletteAction])?) {
    pages.removeAll { $0.view == nil || ($0.view === view && actions == nil) }
    guard let actions else { return }
    if let page = pages.first(where: { $0.view === view }) {
      page.source.actions = actions
    } else {
      let source = PagePaletteSource()
      source.actions = actions
      pages.append(Page(view: view, source: source))
    }
  }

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

extension NativeViewContext {
  var pagePaletteSources: PagePaletteSources? {
    get { self[PaletteSourceKey.self] }
    set { self[PaletteSourceKey.self] = newValue }
  }

  private enum PaletteSourceKey: NativeContextKey {
    static let defaultValue: PagePaletteSources? = nil
  }

  /// Offers actions while the view is mounted in the active pane. Capture view owners weakly.
  public func pagePaletteActions(
    on view: NativeView, _ actions: @escaping @MainActor () -> [PagePaletteAction]
  ) {
    let active = isActiveTabPane && !isTabContentHidden
    pagePaletteSources?.update(view, actions: active ? actions : nil)
  }
}
