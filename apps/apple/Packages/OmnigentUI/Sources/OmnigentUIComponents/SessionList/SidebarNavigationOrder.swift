public import Foundation
import SwiftUI

/// The sidebar's rows in the order the user sees them, for Previous and Next Session and the
/// numbered session keys (the web's `useSessionNumberHotkeys`).
public enum SidebarNavigationOrder {
  /// Collapsed section titles, newline-separated (the sidebar's `@AppStorage`).
  static let collapsedSectionsKey = "omnigent:sidebar-collapsed-sections"
  /// Expanded project ids, newline-separated (the sidebar's `@AppStorage`).
  static let expandedProjectsKey = "omnigent:sidebar-expanded-projects"

  nonisolated static func scoped(_ key: String, account: String?) -> String {
    account.map { "\(key):\($0)" } ?? key
  }

  /// Adopts the old device-wide choices for the first identified workspace that opens them.
  /// - Parameters:
  ///   - account: The server and viewer restoring their sidebar.
  ///   - defaults: The preference store.
  @MainActor public static func adoptLegacyDisclosures(
    for account: String, defaults: UserDefaults = .standard
  ) {
    let owner = "omnigent:sidebar-legacy-disclosure-account"
    guard defaults.string(forKey: owner) == nil else { return }
    for key in [expandedProjectsKey, collapsedSectionsKey, ProjectShowAll.key] {
      if let text = defaults.string(forKey: key) {
        let target = scoped(key, account: account)
        if defaults.object(forKey: target) == nil { defaults.set(text, forKey: target) }
      }
    }
    defaults.set(account, forKey: owner)
  }

  /// The project folders the sidebar keeps open, as it saved them.
  /// - Parameters:
  ///   - account: The server and viewer, if supplied.
  ///   - defaults: Where the sidebar keeps them.
  /// - Returns: Their ids.
  public static func expandedProjects(account: String? = nil, defaults: UserDefaults = .standard)
    -> Set<String>
  {
    lines(defaults.string(forKey: scoped(expandedProjectsKey, account: account)))
  }

  /// Session ids top to bottom, open sections and expanded projects only.
  /// - Parameters:
  ///   - state: The sidebar.
  ///   - defaults: Where the sidebar keeps its collapsed sections and expanded projects.
  /// - Returns: The ids.
  @MainActor public static func sessionIDs(
    _ state: SidebarViewState, defaults: UserDefaults = .standard
  ) -> [String] {
    sessionIDs(
      state,
      collapsed: lines(
        defaults.string(forKey: scoped(collapsedSectionsKey, account: state.disclosureAccount))),
      expandedProjects: expandedProjects(account: state.disclosureAccount, defaults: defaults),
      defaults: defaults)
  }

  /// The sessions Control-Command-1 to 9 and 0 open: the first ten rows on screen, top to
  /// bottom, once each and without unsent nested-agent drafts (the web's numbered rows).
  /// - Parameters:
  ///   - state: The sidebar.
  ///   - defaults: Where the sidebar keeps its collapsed sections and expanded projects.
  /// - Returns: Up to ten ids.
  @MainActor public static func numberedIDs(
    _ state: SidebarViewState, defaults: UserDefaults = .standard
  ) -> [String] {
    numbered(sessionIDs(state, defaults: defaults), drafts: Set(state.nestedDrafts.keys))
  }

  static func numbered(_ ids: [String], drafts: Set<String>) -> [String] {
    var seen = Set<String>()
    return Array(ids.filter { !drafts.contains($0) && seen.insert($0).inserted }.prefix(10))
  }

  /// The Pinned section's ids in order, without the members of collapsed families; none while
  /// it is collapsed, as on the web.
  /// - Parameters:
  ///   - state: The sidebar.
  ///   - defaults: Where the sidebar keeps its collapsed sections.
  /// - Returns: The ids.
  @MainActor public static func pinnedIDs(
    _ state: SidebarViewState, defaults: UserDefaults = .standard
  ) -> [String] {
    let collapsed = lines(
      defaults.string(forKey: scoped(collapsedSectionsKey, account: state.disclosureAccount)))
    let pinned = SidebarSections.sections(state).first(where: \.isPinned)
    guard let pinned, !collapsed.contains(pinned.title) else { return [] }
    return state.visibleRows(pinned.sessions, in: .section(pinned.title))
      .map(\.id)
  }

  /// A group's saved-order ids top to bottom, as its sort shows them: a project's families by
  /// their ids, once each, and Pinned's pins.
  /// - Parameters:
  ///   - group: Pinned, or a project.
  ///   - state: The sidebar.
  /// - Returns: The ids.
  public static func groupIDs(_ group: SessionGroup, in state: SidebarViewState) -> [String] {
    SidebarSections.orderIDs(SidebarSections.units(of: group, in: state), in: group)
  }

  /// The session `offset` rows from `current`, wrapping at the ends. Off the list, forward
  /// enters at the top and back at the bottom.
  /// - Parameters:
  ///   - current: The open session, if any.
  ///   - offset: `1` for next, `-1` for previous.
  ///   - ids: The sidebar's order.
  /// - Returns: The session to open, or `nil` when there is none to move to.
  public static func step(from current: String?, by offset: Int, in ids: [String]) -> String? {
    guard !ids.isEmpty else { return nil }
    guard let current, let index = ids.firstIndex(of: current) else {
      return offset > 0 ? ids.first : ids.last
    }
    let next = ids[((index + offset) % ids.count + ids.count) % ids.count]
    return next == current ? nil : next
  }

  static func sessionIDs(
    _ state: SidebarViewState, collapsed: Set<String>, expandedProjects: Set<String>,
    shownInProject: [String: Int] = [:], defaults: UserDefaults = .standard
  ) -> [String] {
    let index = SidebarFamilies.Index(state.list.sessions)
    let open = SidebarSections.sections(state, index: index).filter {
      !collapsed.contains($0.title)
    }
    // A collapsed family's members are not on screen; its head is.
    return open.flatMap { (section: SidebarSections.Section) -> [String] in
      guard section.isProjects else {
        return state.visibleRows(section.sessions, in: .section(section.title))
          .map(\.id)
      }
      return state.projects.filter { expandedProjects.contains($0.id) }.flatMap { project in
        let members = SidebarSections.sessions(of: project, in: state, index: index)
        let count = ProjectFolderPaging.visibleCount(
          count: members.count,
          shown: shownInProject[project.id]
            ?? ProjectShowAll.shown(project.id, account: state.disclosureAccount, in: defaults),
          selectedIndex: nil)
        return state.visibleRows(members.prefix(count), in: .project(project.id))
          .map(\.id)
      }
    }
  }

  static func lines(_ text: String?) -> Set<String> {
    Set((text ?? "").split(separator: "\n").map(String.init))
  }
}
