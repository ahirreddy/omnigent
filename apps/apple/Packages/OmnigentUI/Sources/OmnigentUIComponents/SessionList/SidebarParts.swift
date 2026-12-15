import Foundation
import OmnigentAuthUI
import OmnigentPlatform

/// The sidebar header: the Omnigent wordmark (which starts a new session, as the web's brand
/// link), the server switcher, and the web's Search and Settings buttons.
struct SidebarHeader {
  let state: SidebarViewState
  let actions: SidebarActions
  var phoneStyle = false
  #if os(macOS)
    typealias Content = MacSidebarHeader
  #else
    typealias Content = MobileSidebarHeader
  #endif

  var insets: ContentInsets {
    .init(
      top: Theme.Spacing.small, leading: phoneStyle ? 28 : Theme.Spacing.large,
      bottom: Theme.Spacing.small, trailing: phoneStyle ? Theme.Spacing.small : Theme.Spacing.large)
  }

  func content(in context: NativeViewContext) -> Content {
    let name = context.appBranding?.name ?? AppBranding.defaultAppName
    let search = context.openCommandPalette.map { action in { action() } }
    #if os(macOS)
      return MacSidebarHeader(
        state: state, actions: actions, brand: name, openSearch: search,
        openSettings: context.openSettingsPage.map { action in { action() } })
    #else
      return MobileSidebarHeader(
        state: state, actions: actions, brand: name, openSearch: search)
    #endif
  }

  func makeView(in context: NativeViewContext = .init()) -> NativeStack {
    NativeStack(insets: insets, views: [content(in: context).makeView(in: context)])
  }
}

/// The web's filter menu: Grouping, Display (which sessions), Ordering, then Show (the row's
/// fields). Shared sessions is offered only on a server with sharing.
struct DisplayMenu {
  let options: SessionDisplayOptions
  var showsShared = true
  var savedViews: SidebarSavedViewMenu?
  let set: @MainActor (SessionDisplayOptions) -> Void

  var displayItems: DisplayMenuItems {
    DisplayMenuItems(options: options, showsShared: showsShared, set: set)
  }

}

/// The display menu's items, for the sidebar's menu and the menu bar's.
struct DisplayMenuItems {
  let options: SessionDisplayOptions
  let showsShared: Bool
  let set: @MainActor (SessionDisplayOptions) -> Void

  var scopes: [SessionShowScope] {
    SessionShowScope.allCases.filter { showsShared || $0 != .shared }
  }

  func detailBinding(_ detail: SessionRowDetail) -> NativeValue<Bool> {
    NativeValue(
      get: { options.details.contains(detail) },
      set: { isOn in
        var copy = options
        if isOn { copy.details.insert(detail) } else { copy.details.remove(detail) }
        set(copy)
      })
  }

  func binding<Value>(_ keyPath: WritableKeyPath<SessionDisplayOptions, Value>) -> NativeValue<
    Value
  > {
    NativeValue(
      get: { options[keyPath: keyPath] },
      set: { value in
        var copy = options
        copy[keyPath: keyPath] = value
        set(copy)
      })
  }
}

struct UndoBar {
  let banner: UndoBanner
  let actions: SidebarActions

  var bar: SidebarNativeBar {
    SidebarNativeBar(.undo, message: banner.message, note: banner.note, controls: controls)
  }

  private var controls: [SidebarBarAction] {
    var result: [SidebarBarAction] = []
    if case .archived = banner.kind, let viewArchived = actions.viewArchived {
      result.append(
        .init(
          id: "undo-view-archived", title: String(localized: "View archived"), run: viewArchived))
    }
    if let undo = actions.undo {
      result.append(
        .init(
          id: "undo-action", title: String(localized: "Undo"), run: { undo(banner) }))
    }
    if let dismiss = actions.dismissUndo {
      result.append(
        .init(
          id: "undo-dismiss", title: String(localized: "Dismiss"), symbol: "xmark", run: dismiss))
    }
    return result
  }
}
