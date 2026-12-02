public import Foundation
import SwiftUI

/// The filters applied together to the sidebar’s owner and display choices.
nonisolated public struct SidebarSessionFilters: Codable, Hashable, Sendable {
  /// Filter by linked pull request state.
  public enum PullRequest: String, Codable, CaseIterable, Sendable {
    /// Every pull request state, including unknown.
    case all
    /// Open, including drafts.
    case open
    /// Open drafts.
    case draft
    /// Closed or merged.
    case closed
    /// The server has synced the session and found no pull request.
    case none

    var label: String {
      switch self {
      case .all: "Any pull request"
      case .open: "Open pull request"
      case .draft: "Draft pull request"
      case .closed: "Merged or closed pull request"
      case .none: "Without a pull request"
      }
    }

    func matches(_ info: SessionRowInfo?) -> Bool {
      let status = info?.pullRequest?.status
      switch self {
      case .all: return true
      case .open: return status == "Open" || status == "Draft"
      case .draft: return status == "Draft"
      case .closed: return status == "Merged" || status == "Closed"
      case .none: return info?.pullRequest == nil && info?.pullRequestsSynced == true
      }
    }
  }

  /// Pull request state to retain.
  public var pullRequest = PullRequest.all
  /// Status group title, or all when absent.
  public var status: String?
  /// Harness identifier, empty for sessions without one and absent for all.
  public var harness: String?
  /// Folder identifier, empty for unfiled sessions and absent for all.
  public var project: String?

  /// Unfiltered.
  public init() {}

  /// The sessions these filters keep, including the currently open session.
  public func matching(_ state: SidebarViewState, keeping selected: String? = nil)
    -> [SessionSummary]
  {
    guard self != Self() else { return state.list.sessions }
    let filed = projectIDs(in: state)
    return state.list.sessions.filter { row in
      row.id == selected || matches(row, in: state, projectID: filed[row.id])
    }
  }

  func projectIDs(in state: SidebarViewState) -> [String: String] {
    guard project != nil else { return [:] }
    return state.projects.reduce(into: [:]) { folders, project in
      for id in project.sessionIds { folders[id] = project.id }
    }
  }

  func matches(_ row: SessionSummary, in state: SidebarViewState, projectID: String?) -> Bool {
    let info = state.rowInfo[row.id]
    return pullRequest.matches(info)
      && (status == nil || status == SidebarSections.statusTitle(row, state: state))
      && (harness == nil || harness == (info?.harness ?? ""))
      && (project == nil || project == (projectID ?? ""))
  }
}

/// A named set of sidebar settings stored for a server account on this device.
nonisolated public struct SidebarSavedView: Identifiable, Codable, Hashable, Sendable {
  /// Stable identifier.
  public var id: String
  /// Viewer’s name.
  public var name: String
  /// Grouping, sort order, ownership scope and row detail fields.
  public var display: SessionDisplayOptions
  /// Filters saved alongside the display options.
  public var filters: SidebarSessionFilters

  /// Creates a saved view from the current settings.
  public init(
    id: String = UUID().uuidString, name: String, display: SessionDisplayOptions,
    filters: SidebarSessionFilters
  ) {
    self.id = id
    self.name = name
    self.display = display
    self.filters = filters
  }
}

/// Enabled filter and saved-view actions from the connected server.
public struct SidebarSavedViewActions {
  /// Updates the currently applied filters.
  public var choose: (SidebarSessionFilters) -> Void
  /// Opens the naming dialog.
  public var save: () -> Void
  /// Applies a saved view.
  public var apply: (String) -> Void
  /// Removes a saved view, offering undo.
  public var delete: (String) -> Void

  /// Creates the actions for the current account.
  public init(
    choose: @escaping (SidebarSessionFilters) -> Void, save: @escaping () -> Void,
    apply: @escaping (String) -> Void, delete: @escaping (String) -> Void
  ) {
    self.choose = choose
    self.save = save
    self.apply = apply
    self.delete = delete
  }
}

extension SidebarSavedViewActions {
  /// Runs a palette command against the same actions as the sidebar menu.
  public func perform(_ command: SidebarViewCommand) {
    switch command {
    case .save: save()
    case .apply(let id): apply(id)
    case .delete(let id): delete(id)
    }
  }
}

nonisolated struct SidebarSavedMenuState: Hashable {
  struct Project: Hashable, Identifiable {
    let id: String
    let name: String
  }
  let savedFilters: SidebarSessionFilters
  let savedViews: [SidebarSavedView]
  let display: SessionDisplayOptions
  let harnesses: [String]
  let projects: [Project]

  struct FilterChoice: Identifiable {
    let id: String?
    let title: String

    func label(locale: Locale) -> String {
      if let id, !id.isEmpty { return title }
      return String(localized: String.LocalizationValue(title), locale: locale)
    }
  }

  var statusChoices: [FilterChoice] {
    [.init(id: nil, title: "Any status")]
      + SidebarSections.statusTitles.map { .init(id: $0, title: $0) }
  }

  var harnessChoices: [FilterChoice] {
    [.init(id: nil, title: "Any harness"), .init(id: "", title: "No harness")]
      + harnesses.map { .init(id: $0, title: HarnessAppearance(harness: $0).label) }
  }

  var projectChoices: [FilterChoice] {
    [.init(id: nil, title: "Any project"), .init(id: "", title: "No project")]
      + projects.map { .init(id: $0.id, title: $0.name) }
  }

  func matches(_ view: SidebarSavedView) -> Bool {
    view.display == display && view.filters == savedFilters
  }

  init(_ state: SidebarViewState) {
    savedFilters = state.savedFilters
    savedViews = state.savedViews
    display = state.display
    harnesses = Set(state.rowInfo.values.compactMap(\.harness)).filter { !$0.isEmpty }.sorted()
    projects = state.filingProjects.map { Project(id: $0.id, name: $0.name) }
  }
}

struct SidebarSavedViewMenu: View {
  @Environment(\.locale) private var locale
  let state: SidebarSavedMenuState
  let actions: SidebarSavedViewActions

  var body: some View {
    Menu("Filters") {
      Picker("Pull request", selection: binding(\.pullRequest)) {
        ForEach(SidebarSessionFilters.PullRequest.allCases, id: \.self) { Text($0.label).tag($0) }
      }
      Picker("Status", selection: binding(\.status)) { choices(state.statusChoices) }
      Picker("Harness", selection: binding(\.harness)) { choices(state.harnessChoices) }
      Picker("Project", selection: binding(\.project)) { choices(state.projectChoices) }
      Button("Clear Filters") { actions.choose(SidebarSessionFilters()) }
        .disabled(state.savedFilters == SidebarSessionFilters())
    }
    Menu("Saved Views") {
      ForEach(state.savedViews) { view in
        Button {
          actions.apply(view.id)
        } label: {
          if state.matches(view) {
            Label(view.name, systemImage: "checkmark")
          } else {
            Text(view.name)
          }
        }
      }
      Button("Save Current View…", action: actions.save)
      if !state.savedViews.isEmpty {
        Menu("Delete Saved View") {
          ForEach(state.savedViews) { view in Button(view.name) { actions.delete(view.id) } }
        }
      }
    }
  }

  private func choices(_ options: [SidebarSavedMenuState.FilterChoice]) -> some View {
    ForEach(options) { Text($0.label(locale: locale)).tag($0.id) }
  }

  func binding<Value>(_ key: WritableKeyPath<SidebarSessionFilters, Value>) -> Binding<
    Value
  > {
    Binding(
      get: { state.savedFilters[keyPath: key] },
      set: { value in
        var changed = state.savedFilters
        changed[keyPath: key] = value
        actions.choose(changed)
      })
  }
}

/// The web's sidebar "Show" choice.
nonisolated public enum SessionShowScope: String, Hashable, Sendable, CaseIterable, Codable {
  /// All sessions.
  case all
  /// Sessions I created.
  case mine
  /// Sessions shared with me.
  case shared
  /// Archived sessions.
  case archived

  /// The menu title.
  public var title: String {
    switch self {
    case .all: "All sessions"
    case .mine: "My sessions"
    case .shared: "Shared sessions"
    case .archived: "Archived sessions"
    }
  }
}

extension DisplayMenu {
  init(
    state: SidebarViewState, actions: SidebarActions,
    set: @escaping @MainActor (SessionDisplayOptions) -> Void
  ) {
    self.init(
      options: state.display, showsShared: state.showsSharedScope,
      savedViews: actions.savedViews.map {
        SidebarSavedViewMenu(state: SidebarSavedMenuState(state), actions: $0)
      },
      set: set)
  }
}
