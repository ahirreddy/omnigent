import SwiftUI

/// The server and settings choices shown by both sidebar headers.
@MainActor
struct SidebarServerMenu {
  struct Item: Identifiable {
    let id: String
    let title: String
    var symbol: String?
    var checked = false
    var enabled = true
    var identifier: String?
    let perform: @MainActor (SidebarServerMenu) -> Void
  }

  enum SectionID { case organization, recents, account, settings }

  struct Group: Identifiable {
    let id: SectionID
    let title: String?
    let items: [Item]
  }

  let state: SidebarViewState
  let actions: SidebarActions
  let locale: Locale
  let openSettingsScreen: OpenSettingsScreenAction?
  let openAppearanceSettings: OpenAppearanceSettingsAction?
  let openNotificationSettings: OpenNotificationSettingsAction?

  var groups: [Group] {
    let current = state.currentServerID
    var account: [Item] = []
    if actions.addServer != nil {
      account.append(
        Item(
          id: "connect", title: String(localized: "Connect to New Server…", locale: locale),
          symbol: "plus"
        ) {
          $0.actions.addServer?()
        })
    }
    if actions.signOut != nil {
      let name = state.currentServer?.name ?? "none"
      account.append(
        Item(
          id: "sign-out", title: String(localized: "Sign Out of \(name)", locale: locale),
          symbol: "rectangle.portrait.and.arrow.right", identifier: "sidebar-sign-out"
        ) {
          if $0.state.currentServerID == current { $0.actions.signOut?() }
        })
    }

    var settings: [Item] = []
    if actions.openServerSettings != nil {
      settings.append(
        Item(
          id: "server-settings", title: String(localized: "Server Settings…", locale: locale),
          symbol: "gearshape"
        ) {
          if $0.state.currentServerID == current { $0.actions.openServerSettings?() }
        })
    }
    if openSettingsScreen != nil {
      settings.append(
        Item(
          id: "settings", title: String(localized: "Settings…", locale: locale),
          symbol: "gearshape", identifier: "sidebar-settings-screen"
        ) {
          $0.openSettingsScreen?()
        })
    } else {
      if openAppearanceSettings != nil {
        settings.append(
          Item(
            id: "appearance", title: String(localized: "Appearance…", locale: locale),
            symbol: "paintpalette", identifier: "sidebar-appearance"
          ) {
            if $0.openSettingsScreen == nil { $0.openAppearanceSettings?() }
          })
      }
      if openNotificationSettings != nil {
        settings.append(
          Item(
            id: "notifications", title: String(localized: "Notifications…", locale: locale),
            symbol: "bell.badge", identifier: "sidebar-notifications"
          ) {
            if $0.openSettingsScreen == nil { $0.openNotificationSettings?() }
          })
      }
    }

    return [
      Group(
        id: .organization,
        title: String(localized: "Provided by your organization", locale: locale),
        items: state.servers.filter(\.isOrganization).map(serverItem)),
      Group(
        id: .recents, title: String(localized: "Recents", locale: locale),
        items: state.servers.filter { !$0.isOrganization }.map(serverItem)),
      Group(id: .account, title: nil, items: account),
      Group(id: .settings, title: nil, items: settings),
    ]
  }

  private func serverItem(_ server: ServerChoice) -> Item {
    let id = server.id
    let selected = id == state.currentServerID
    return Item(
      id: id, title: server.name, checked: selected,
      enabled: !selected && actions.switchServer != nil
    ) { latest in
      guard latest.state.currentServerID != id,
        let choice = latest.state.servers.first(where: { $0.id == id })
      else { return }
      latest.actions.switchServer?(choice)
    }
  }
}

struct SidebarServerMenuItems: View {
  let state: SidebarViewState
  let actions: SidebarActions
  @Environment(\.locale) private var locale
  @Environment(\.openSettingsScreen) private var openSettings
  @Environment(\.openAppearanceSettings) private var openAppearance
  @Environment(\.openNotificationSettings) private var openNotifications

  var body: some View {
    let menu = SidebarServerMenu(
      state: state, actions: actions, locale: locale,
      openSettingsScreen: openSettings, openAppearanceSettings: openAppearance,
      openNotificationSettings: openNotifications)
    ForEach(menu.groups.filter { !$0.items.isEmpty }) { group in
      if let title = group.title {
        Section {
          buttons(group, menu)
        } header: {
          Text(verbatim: title)
        }
      } else {
        Divider()
        buttons(group, menu)
      }
    }
  }

  private func buttons(_ group: SidebarServerMenu.Group, _ menu: SidebarServerMenu) -> some View {
    ForEach(group.items) { item in
      let button = Button {
        item.perform(menu)
      } label: {
        if let symbol = item.checked ? "checkmark" : item.symbol {
          Label(item.title, systemImage: symbol)
        } else {
          Text(verbatim: item.title)
        }
      }
      .disabled(!item.enabled)
      if let identifier = item.identifier {
        button.accessibilityIdentifier(identifier)
      } else {
        button
      }
    }
  }
}
