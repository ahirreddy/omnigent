import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct ArchivedSessionsPane: SettingsPane {
  let sessions: [SessionSummary]
  let info: [String: ArchivedSessionInfo]
  let projects: [SettingChoice]
  let hasMore: Bool
  let actions: ServerSettingsActions
  var selectedProject: String?
  var revision = 0
  var projectFailure: String?
  static func controls(_ input: NativeValue<Self>, in context: NativeViewContext) -> NativeView {
    ArchivedSessionsList(source: input, in: context)
  }
}

struct ArchivedGroup: Equatable {
  let label: String
  let sessions: [SessionSummary]

  static func groups(
    _ sessions: [SessionSummary], now: Date, calendar: Calendar = .current
  ) -> [Self] {
    guard !sessions.isEmpty else { return [] }
    let labelForDate = dateLabel(now: now, calendar: calendar)
    var labels: [String] = []
    var members: [String: [SessionSummary]] = [:]
    for session in sessions {
      let key = labelForDate(session.updatedAt.unixDate)
      if members[key] == nil { labels.append(key) }
      members[key, default: []].append(session)
    }
    return labels.map { Self(label: $0, sessions: members[$0] ?? []) }
  }

  static func label(_ date: Date, _ now: Date, _ calendar: Calendar) -> String {
    dateLabel(now: now, calendar: calendar)(date)
  }

  private static func dateLabel(now: Date, calendar: Calendar) -> (Date) -> String {
    let today = calendar.startOfDay(for: now)
    func ago(_ days: Int) -> Date {
      calendar.date(byAdding: .day, value: -days, to: today) ?? today
    }
    let (yesterday, week, month) = (ago(1), ago(7), ago(30))
    var style = Date.FormatStyle.dateTime.month(.wide).year()
    (style.calendar, style.timeZone) = (calendar, calendar.timeZone)
    return { date in
      if date >= today { return "Today" }
      if date >= yesterday { return "Yesterday" }
      if date >= week { return "Previous 7 days" }
      if date >= month { return "Previous 30 days" }
      return date.formatted(style)
    }
  }
}

private enum ArchiveSectionID: Hashable {
  case header
  case date(String)
  case loadMore
}

private enum ArchiveRowID: Hashable {
  case header
  case session(String)
  case loadMore
}

private final class ArchivedSessionsList: NativeSlot {
  private let source: NativeValue<ArchivedSessionsPane>
  private let context: NativeViewContext
  private let selection = NativeValue<Set<String>>.local([])
  private let localProject = NativeValue<String?>.local(nil)
  private let retryCount = NativeValue.local(0)
  private let changes = NativeObservation()
  private let defaults = SettingsDefaultsMonitor()
  private let discovery = NativeObservation()
  private let list: NativeListView<ArchiveSectionID, ArchiveRowID>
  private var task: Task<Void, Never>?
  private var sessionsByID: [String: SessionSummary] = [:]
  private var groups: [ArchivedGroup] = []
  private var protectedIDs: Set<String> = []
  private var lastCanRestore = false
  private var lastCanDelete = false
  private var headerView: NativeView?
  private var reveal: SettingsReveal?

  init(source: NativeValue<ArchivedSessionsPane>, in context: NativeViewContext) {
    (self.source, self.context) = (source, context)
    list = NativeListView(
      style: platformValue(mac: .plain, ios: .insetGrouped), scrolls: true,
      rowHeight: platformValue(mac: .fixed(44), ios: .automatic(estimated: 70)))
    super.init(frame: .zero)
    (list.selectionMode, list.highlightStyle) = (.none, .none)
    (list.preserveScrollAnchor, list.allowsInnerControlFocus) = (true, true)
    list.isAnchorCandidate = {
      if case .session = $0 { return true }
      return false
    }
    list.trailingSwipeActions = { [weak self] in self?.rowActions(for: $0) ?? [] }
    list.contextMenu = { [weak self] in self?.rowActions(for: $0) ?? [] }
    configurePlatform()
    attachmentDidChange = { [weak self] in self?.discover($0) }
    defaults.watch(context.settingsDefaults) { [weak self] in self?.refresh() }
    refresh()
  }
  deinit { task?.cancel() }

  private var storedRetention: String? {
    get { context.settingsDefaults.string(forKey: ArchivedRetention.key) }
    set { context.settingsDefaults.set(newValue, forKey: ArchivedRetention.key) }
  }
  private var shownProject: String? {
    let state = source.value
    if state.actions.selectArchiveProject != nil { return state.selectedProject }
    return localProject.value.flatMap { id in state.projects.contains { $0.id == id } ? id : nil }
  }
  private var visibleSessions: [SessionSummary] {
    let state = source.value
    guard state.actions.selectArchiveProject == nil, let shownProject else { return state.sessions }
    return state.sessions.filter { state.info[$0.id]?.projectID == shownProject }
  }

  private func discover(_ attached: Bool) {
    task?.cancel()
    discovery.cancel()
    guard attached else { return }
    discovery.bind(
      { [source, retryCount] in [source.value.revision, retryCount.value] },
      update: { [weak self] _ in
        guard let self else { return }
        task?.cancel()
        guard let scan = source.value.actions.discoverArchivedProjects else { return }
        task = Task { if !Task.isCancelled { await scan() } }
      })
  }

  private func refresh() {
    changes.observe { [weak self] in
      guard let self else { return }
      let (state, visible) = (source.value, visibleSessions)
      let nextGroups = ArchivedGroup.groups(visible, now: .now)
      let nextProtected = Set(state.info.compactMap { $0.value.canDelete ? nil : $0.key })
      let (canRestore, canDelete) = (state.actions.unarchive != nil, state.actions.delete != nil)
      let heightsChanged =
        groups != nextGroups || protectedIDs != nextProtected
        || lastCanRestore != canRestore || lastCanDelete != canDelete
      (groups, protectedIDs, lastCanRestore, lastCanDelete) = (
        nextGroups, nextProtected, canRestore, canDelete
      )
      sessionsByID = visible.keyed(by: \.id)
      list.isEnabled = context.isEnabled
      let header = makeHeader(visible: visible, state: state)
      headerView = header
      let nextSections = buildSections(
        groups: nextGroups, hasLoadMore: state.hasMore && state.actions.loadMoreArchived != nil)
      let structureChanged = list.sections != nextSections
      if structureChanged { list.apply(sections: nextSections) } else { list.reconfigureVisible() }
      applyPlatform(
        header: header, emptyMessage: visible.isEmpty ? emptyText(state) : nil,
        state: state, heightsChanged: heightsChanged && !structureChanged)
    }
  }

  private func buildSections(groups: [ArchivedGroup], hasLoadMore: Bool)
    -> [NativeListSection<ArchiveSectionID, ArchiveRowID>]
  {
    let dateSections = groups.map { group in
      NativeListSection<ArchiveSectionID, ArchiveRowID>(
        id: .date(group.label),
        header: platformValue(
          mac: .custom(reuseID: "archive-date", height: 30), ios: .title(group.label)),
        rows: group.sessions.map { .session($0.id) })
    }
    let extra: [NativeListSection<ArchiveSectionID, ArchiveRowID>] =
      hasLoadMore ? [NativeListSection(id: .loadMore, rows: [.loadMore])] : []
    return platformValue(
      mac: dateSections,
      ios: [NativeListSection(id: .header, rows: [.header])] + dateSections + extra)
  }

  private func emptyText(_ state: ArchivedSessionsPane) -> String {
    state.hasMore ? "No archived sessions on this page." : "No archived sessions."
  }
  private func sessionCount(_ count: Int) -> String {
    "\(count) session\(count == 1 ? "" : "s")"
  }

  private func confirmDelete(_ ids: [String]) -> (@MainActor () -> Void)? {
    guard !ids.isEmpty, source.value.actions.delete != nil else { return nil }
    return { [weak self] in
      guard let self else { return }
      context.confirm(
        "Delete \(sessionCount(ids.count))?",
        message: "Their history is deleted for everyone. This can't be undone.",
        accept: "Delete", destructive: true
      ) { [weak self] in
        guard let self else { return }
        let current = source.value
        let allowed = Set(
          current.sessions.lazy.filter { current.info[$0.id]?.canDelete != false }.map(\.id))
        let confirmed = ids.filter(allowed.contains)
        guard !confirmed.isEmpty else { return }
        selection.value.subtract(confirmed)
        current.actions.delete?(confirmed)
      }
    }
  }

  private func makeHeader(visible: [SessionSummary], state: ArchivedSessionsPane) -> NativeView {
    settingsForm(in: context, spacing: 8) { col in
      let days = ArchivedRetention.days(storedRetention)
      let retention = NativeValue<Int?>(
        { [weak self] in ArchivedRetention.days(self?.storedRetention) },
        { [weak self] in
          let text = $0.map(String.init)
          if self?.storedRetention != text { self?.storedRetention = text }
        })
      var rows: [NativeView] = [
        col.choice(
          "Mark as expired after", identifier: "settings.archived.retention",
          selection: retention, choices: ArchivedRetention.choices, title: ArchivedRetention.title)
      ]
      if !state.projects.isEmpty {
        let projectChoice = NativeValue<String?>(
          { [weak self] in self?.shownProject },
          { [weak self] id in
            guard let self else { return }
            if let select = source.value.actions.selectArchiveProject {
              select(source.value.projects.first { $0.id == id })
            } else {
              localProject.value = id
            }
          })
        rows.append(
          col.pickOptional(
            "Project", id: "settings.archived.project", selection: projectChoice,
            options: state.projects, noneTitle: "All projects"))
      }
      if let failure = state.projectFailure {
        rows.append(
          ContentPair(
            context.formDetail(failure),
            context.actionButton("Retry project list", id: "settings.archived.retry") {
              [retryCount] in retryCount.value += 1
            }))
      }
      let expired = ArchivedRetention.expired(visible, info: state.info, days: days, now: .now)
      if !expired.isEmpty, let days {
        let deleteExpired = confirmDelete(expired)
        let title =
          "\(sessionCount(expired.count)) \(state.hasMore ? "on loaded pages " : "")past the \(days)-day retention"
        rows.append(
          ContentPair(
            contentCaption(title, symbol: "clock.badge.exclamationmark", in: context),
            context.actionButton(
              "Delete Expired…", id: "settings.archived.delete-expired",
              enabled: deleteExpired != nil, tint: .systemRed
            ) { deleteExpired?() }))
      }
      if visible.isEmpty {
        if platformValue(mac: false, ios: true) {
          rows.append(context.formDetail(emptyText(state)))
        }
      } else {
        let ids = visible.compactMap { selection.value.contains($0.id) ? $0.id : nil }
        let deletable = ids.filter { state.info[$0]?.canDelete ?? true }
        let allSelected = NativeValue<Bool>(
          { [selection] in
            !visible.isEmpty && visible.allSatisfy { selection.value.contains($0.id) }
          },
          { [selection] in selection.value = $0 ? Set(visible.map(\.id)) : [] })
        let select = ContentToggle(
          ids.isEmpty ? "Select all" : "\(ids.count) selected", isOn: allSelected,
          identifier: "settings.archived.select-all", in: context)
        let restore = context.actionButton(
          "Unarchive", id: "settings.archived.unarchive",
          enabled: !ids.isEmpty && state.actions.unarchive != nil
        ) { [weak self] in
          guard let self, let unarchive = source.value.actions.unarchive else { return }
          selection.value = []
          unarchive(ids)
        }
        let deleteAction = confirmDelete(deletable)
        let delete = context.actionButton(
          "Delete…", id: "settings.archived.delete", enabled: deleteAction != nil, tint: .systemRed,
          help: deletable.count < ids.count ? "Only your own sessions can be deleted." : nil
        ) { deleteAction?() }
        rows.append(context.bar([restore, delete], leading: select))
      }
      return rows
    }
  }

  private func rowActions(for row: ArchiveRowID) -> [NativeListAction] {
    guard context.isEnabled, case .session(let id) = row, sessionsByID[id] != nil else { return [] }
    var actions: [NativeListAction] = []
    if lastCanDelete && !protectedIDs.contains(id) {
      actions.append(
        NativeListAction(title: "Delete\u{2026}", symbol: "trash", isDestructive: true) {
          [weak self] in self?.performRemove(id)
        })
    }
    if lastCanRestore {
      actions.append(
        NativeListAction(title: "Unarchive", symbol: "tray.and.arrow.up") { [weak self] in
          self?.performRestore(id)
        })
    }
    return actions
  }

  private func performSelect(_ id: String) {
    if context.isEnabled, sessionsByID[id] != nil { selection.value.toggle(id) }
  }
  private func performRestore(_ id: String) {
    guard context.isEnabled, let session = sessionsByID[id] else { return }
    source.value.actions.unarchive?([session.id])
    source.value.actions.openSession?(session.id)
  }
  private func performRemove(_ id: String) {
    if context.isEnabled, sessionsByID[id] != nil, !protectedIDs.contains(id) {
      confirmDelete([id])?()
    }
  }

  #if os(macOS)
    private let headerSlot = NativeSlot(frame: .zero)
    private let bodySlot = NativeSlot(frame: .zero)
    private let moreSlot = NativeSlot(frame: .zero)

    private func configurePlatform() {
      let stack = NativeStack(spacing: 8)
      stack.append(headerSlot)
      stack.append(contentDivider(), fixed: 1)
      stack.append(bodySlot, share: 1)
      stack.append(moreSlot)
      content = stack
      list.tableView.configureAccessibility(label: "Archived sessions")
      list.rowHeight = .measured(estimated: 44) { [weak self] row, width in
        guard let self, case .session(let id) = row, let session = sessionsByID[id] else {
          return 44
        }
        return MacArchiveSessionCell.height(
          for: session, width: width, restore: lastCanRestore,
          delete: lastCanDelete && !protectedIDs.contains(id))
      }
      list.makeHeader = { _ in
        NativeLabel(
          "", font: .boldSystemFont(ofSize: NSFont.smallSystemFontSize), secondary: true, lines: 1)
      }
      list.configureHeader = { view, section in
        if case .date(let label) = section { (view as? NativeLabel)?.value = label }
      }
      list.reuseID = { _ in "archive-session" }
      list.makeRow = { _ in MacArchiveSessionCell() }
      list.configureRow = { [weak self] view, row, _ in
        guard let self, case .session(let id) = row, let session = sessionsByID[id],
          let cell = view as? MacArchiveSessionCell
        else { return }
        cell.apply(
          session, selected: selection.value.contains(id), restore: lastCanRestore,
          delete: lastCanDelete && !protectedIDs.contains(id), enabled: context.isEnabled)
        cell.didSelect = { [weak self] in self?.performSelect(id) }
        cell.didRestore = { [weak self] in self?.performRestore(id) }
        cell.didDelete = { [weak self] in self?.performRemove(id) }
      }
    }

    private func applyPlatform(
      header: NativeView, emptyMessage: String?, state: ArchivedSessionsPane, heightsChanged: Bool
    ) {
      headerSlot.content = header
      bodySlot.content = emptyMessage.map { context.formDetail($0) } ?? list
      moreSlot.content =
        state.hasMore
        ? state.actions.loadMoreArchived.map { ContentAction("Load More", in: context, action: $0) }
        : nil
      if heightsChanged { list.invalidateRowHeights() }
    }
  #else
    private func configurePlatform() {
      content = list
      list.tableView.identify("archived-sessions-list")
      (list.activationPolicy, list.canSelect) = (.singleClick, { $0 == .loadMore })
      list.onActivate = { [weak self] row, _ in
        if row == .loadMore { self?.source.value.actions.loadMoreArchived?() }
      }
      list.reuseID = {
        switch $0 {
        case .header: "archive-header"
        case .session: "archived-session"
        case .loadMore: "archive-page"
        }
      }
      list.makeUIKitCell = { _, key in
        switch key {
        case "archive-header": TouchArchivedHeaderCell(style: .default, reuseIdentifier: key)
        case "archived-session": TouchArchivedSessionCell(style: .default, reuseIdentifier: key)
        default: UITableViewCell(style: .default, reuseIdentifier: key)
        }
      }
      list.configureUIKitCell = { [weak self] cell, row, _ in
        guard let self else { return }
        switch row {
        case .header:
          cell.selectionStyle = .none
          if let headerCell = cell as? TouchArchivedHeaderCell, let headerView {
            headerCell.show(headerView, rtl: context.isRightToLeft)
          }
        case .session(let id):
          cell.selectionStyle = .none
          guard let sessionCell = cell as? TouchArchivedSessionCell, let session = sessionsByID[id]
          else { return }
          var restoreAction: (@MainActor () -> Void)?
          if lastCanRestore { restoreAction = { [weak self] in self?.performRestore(id) } }
          var deleteAction: (@MainActor () -> Void)?
          if lastCanDelete && !protectedIDs.contains(id) {
            deleteAction = { [weak self] in self?.performRemove(id) }
          }
          sessionCell.show(
            session, selected: selection.value.contains(id), enabled: context.isEnabled,
            actions: .init(
              select: { [weak self] in self?.performSelect(id) },
              unarchive: restoreAction, delete: deleteAction))
        case .loadMore:
          cell.selectionStyle = .default
          var config = cell.defaultContentConfiguration()
          (config.text, config.textProperties.color) = ("Load More", .tintColor)
          (cell.contentConfiguration, cell.accessibilityTraits) = (config, .button)
        }
      }
    }

    private func applyPlatform(
      header: NativeView, emptyMessage: String?, state: ArchivedSessionsPane, heightsChanged: Bool
    ) {
      let request = context.settingsRevealRequest?.wrappedValue
      if request != reveal, request?.anchor == "settings.archived.retention" {
        list.reveal(.header, position: .top)
      }
      reveal = request
    }
  #endif
}
