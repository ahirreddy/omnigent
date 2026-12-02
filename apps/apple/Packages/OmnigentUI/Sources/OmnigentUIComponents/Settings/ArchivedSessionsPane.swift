import SwiftUI

/// Archived sessions grouped by when they last changed, as the web's Archived section: a
/// retention that marks old ones expired (with Delete expired), a project filter, per-row
/// Unarchive (which opens the session) and Delete, and a selection for bulk Unarchive and Delete.
/// Only the caller's own sessions offer Delete.
struct ArchivedSessionsPane: View {
  let sessions: [SessionSummary]
  let info: [String: ArchivedSessionInfo]
  let projects: [SettingChoice]
  let hasMore: Bool
  let actions: ServerSettingsActions
  var selectedProject: String?
  var revision = 0
  var projectFailure: String?
  @State private var retry = 0
  @AppStorage(ArchivedRetention.key) private var storedRetention: String?
  @State private var project: String?
  @State private var selection: Set<String> = []
  @State private var pendingDelete: DeleteRequest?

  var body: some View {
    pane
      .confirmationDialog(
        pendingDelete.map { "Delete \(count($0.ids.count))?" } ?? "",
        isPresented: Binding(
          get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
        presenting: pendingDelete
      ) { request in
        Button("Delete", role: .destructive) {
          selection.subtract(request.ids)
          actions.delete?(request.ids)
        }
      } message: { _ in
        Text("Their history is deleted for everyone. This can't be undone.")
      }
  }

  @ViewBuilder private var pane: some View {
    #if os(macOS)
      VStack(alignment: .leading, spacing: 0) {
        VStack(alignment: .leading, spacing: Theme.Spacing.medium) {
          filterControls
          if let days = retentionDays, !expired.isEmpty { expiredRow(days) }
          if !shown.isEmpty { bulkBar }
        }
        .padding(Theme.Spacing.medium)
        .task(id: [revision, retry]) { await actions.discoverArchivedProjects?() }
        Divider()
        if shown.isEmpty {
          emptyMessage.padding(Theme.Spacing.medium)
          Spacer()
        } else {
          MacArchivedSessionsTable(
            groups: ArchivedGroup.groups(shown, now: .now), selection: selection,
            allowsUnarchive: actions.unarchive != nil, allowsDelete: actions.delete != nil,
            protectedIDs: protectedIDs,
            select: { selected($0).wrappedValue.toggle() },
            restore: unarchive, remove: { pendingDelete = DeleteRequest(ids: [$0]) })
        }
        if hasMore, let loadMore = actions.loadMoreArchived {
          Divider()
          Button("Load More", action: loadMore).padding(Theme.Spacing.medium)
        }
      }
    #else
      touchArchive
        .task(id: [revision, retry]) { await actions.discoverArchivedProjects?() }
    #endif
  }

  #if os(iOS)
    private var touchArchive: some View {
      let restore: (@MainActor (SessionSummary) -> Void)? =
        actions.unarchive == nil ? nil : { @MainActor session in unarchive(session) }
      let remove: (@MainActor (String) -> Void)? =
        actions.delete == nil ? nil : { @MainActor id in pendingDelete = DeleteRequest(ids: [id]) }
      return TouchArchivedSessionsTable(
        groups: ArchivedGroup.groups(shown, now: .now), selection: selection,
        protectedIDs: protectedIDs,
        select: { selected($0).wrappedValue.toggle() },
        restore: restore, remove: remove, loadMore: hasMore ? actions.loadMoreArchived : nil,
        header: touchControls)
    }

    private var touchControls: some View {
      VStack(alignment: .leading, spacing: Theme.Spacing.medium) {
        filterControls
        if let days = retentionDays, !expired.isEmpty { expiredRow(days) }
        if shown.isEmpty { emptyMessage } else { bulkBar }
      }
    }
  #endif

  private var emptyMessage: some View {
    Text(hasMore ? "No archived sessions on this page." : "No archived sessions.")
      .foregroundStyle(.secondary)
  }

  private var filterControls: some View {
    Group {
      filters
      if let projectFailure {
        Text(projectFailure).foregroundStyle(.secondary)
        Button("Retry project list") { retry += 1 }
      }
    }
  }

  private var retentionDays: Int? { ArchivedRetention.days(storedRetention) }

  /// The server's chosen filter, or the local selection for a standalone list.
  private var shownProject: String? {
    if actions.selectArchiveProject != nil { return selectedProject }
    return project.flatMap { id in projects.contains { $0.id == id } ? id : nil }
  }

  private var shown: [SessionSummary] {
    guard actions.selectArchiveProject == nil, let shownProject else { return sessions }
    return sessions.filter { info[$0.id]?.projectID == shownProject }
  }

  private var expired: [String] {
    ArchivedRetention.expired(shown, info: info, days: retentionDays, now: .now)
  }

  private var protectedIDs: Set<String> {
    Set(info.compactMap { $0.value.canDelete ? nil : $0.key })
  }

  private func canDelete(_ id: String) -> Bool { info[id]?.canDelete ?? true }

  @ViewBuilder private var filters: some View {
    Picker(
      "Mark as expired after",
      selection: Binding(
        get: { retentionDays },
        set: { days in
          let text = days.map(String.init)
          if storedRetention != text { storedRetention = text }
        })
    ) {
      ForEach(ArchivedRetention.choices, id: \.self) { Text(ArchivedRetention.title($0)).tag($0) }
    }
    .accessibilityIdentifier("settings.archived.retention")
    .settingsSearchAnchor("settings.archived.retention")
    if !projects.isEmpty {
      Picker(
        "Project",
        selection: Binding(
          get: { shownProject },
          set: { id in
            if let select = actions.selectArchiveProject {
              select(projects.first { $0.id == id })
            } else {
              project = id
            }
          })
      ) {
        Text("All projects").tag(String?.none)
        ForEach(projects) { Text($0.title).tag(Optional($0.id)) }
      }
      .accessibilityIdentifier("settings.archived.project")
    }
  }

  private func expiredRow(_ days: Int) -> some View {
    HStack {
      Label(
        "\(count(expired.count)) \(hasMore ? "on loaded pages " : "")past the \(days)-day retention",
        systemImage: "clock.badge.exclamationmark")
      Spacer()
      Button("Delete Expired\u{2026}", role: .destructive) {
        pendingDelete = DeleteRequest(ids: expired)
      }
      .settingsRowButton()
      .disabled(actions.delete == nil)
      .accessibilityIdentifier("settings.archived.delete-expired")
    }
  }

  private var bulkBar: some View {
    let ids = shown.map(\.id).filter(selection.contains)
    let deletable = ids.filter(canDelete)
    return HStack {
      SelectionCheck(
        isOn: allSelected, label: ids.isEmpty ? "Select all" : "\(ids.count) selected")
      Spacer()
      Button("Unarchive") {
        selection = []
        actions.unarchive?(ids)
      }
      .disabled(ids.isEmpty || actions.unarchive == nil)
      Button("Delete\u{2026}", role: .destructive) {
        pendingDelete = DeleteRequest(ids: deletable)
      }
      .disabled(deletable.isEmpty || actions.delete == nil)
      .help(deletable.count < ids.count ? "Only your own sessions can be deleted." : "")
    }
    .settingsRowButton()
  }

  /// Unarchives `session` and opens it.
  private func unarchive(_ session: SessionSummary) {
    actions.unarchive?([session.id])
    actions.openSession?(session.id)
  }

  private var allSelected: Binding<Bool> {
    Binding(
      get: { !shown.isEmpty && shown.allSatisfy { selection.contains($0.id) } },
      set: { selection = $0 ? Set(shown.map(\.id)) : [] })
  }

  private func selected(_ id: String) -> Binding<Bool> {
    Binding(
      get: { selection.contains(id) },
      set: { if $0 { selection.insert(id) } else { selection.remove(id) } })
  }

  private func count(_ sessions: Int) -> String {
    "\(sessions) session\(sessions == 1 ? "" : "s")"
  }
}

/// Sessions waiting for the user to confirm their deletion.
private struct DeleteRequest: Hashable {
  let ids: [String]
}

/// Archived sessions under the web's date labels: Today, Yesterday, Previous 7 days, Previous
/// 30 days, then month and year.
struct ArchivedGroup: Equatable {
  let label: String
  let sessions: [SessionSummary]

  /// Groups `sessions` by when they last changed, one group per label: pages can arrive out of
  /// date order, and the list identifies its sections by label.
  static func groups(
    _ sessions: [SessionSummary], now: Date, calendar: Calendar = .current
  ) -> [Self] {
    guard !sessions.isEmpty else { return [] }
    let label = dateLabel(now: now, calendar: calendar)
    var labels: [String] = []
    var members: [String: [SessionSummary]] = [:]
    for session in sessions {
      let label = label(Date(timeIntervalSince1970: TimeInterval(session.updatedAt)))
      if members[label] == nil { labels.append(label) }
      members[label, default: []].append(session)
    }
    return labels.map { Self(label: $0, sessions: members[$0] ?? []) }
  }

  static func label(_ date: Date, _ now: Date, _ calendar: Calendar) -> String {
    dateLabel(now: now, calendar: calendar)(date)
  }

  private static func dateLabel(now: Date, calendar: Calendar) -> (Date) -> String {
    let today = calendar.startOfDay(for: now)
    func daysAgo(_ days: Int) -> Date {
      calendar.date(byAdding: .day, value: -days, to: today) ?? today
    }
    let yesterday = daysAgo(1)
    let week = daysAgo(7)
    let month = daysAgo(30)
    var style = Date.FormatStyle.dateTime.month(.wide).year()
    style.calendar = calendar
    style.timeZone = calendar.timeZone
    return { date in
      if date >= today { return "Today" }
      if date >= yesterday { return "Yesterday" }
      if date >= week { return "Previous 7 days" }
      if date >= month { return "Previous 30 days" }
      return date.formatted(style)
    }
  }
}

/// A selection checkmark for every platform (the checkbox toggle style is macOS only).
private struct SelectionCheck: View {
  @Binding var isOn: Bool
  let label: String?

  var body: some View {
    Button {
      isOn.toggle()
    } label: {
      HStack(spacing: Theme.Spacing.small) {
        Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
          .foregroundStyle(isOn ? Theme.secondary : .secondary)
          .accessibilityHidden(true)
        if let label { Text(label) }
      }
    }
    .buttonStyle(.borderless)
    .accessibilityAddTraits(isOn ? .isSelected : [])
  }
}
