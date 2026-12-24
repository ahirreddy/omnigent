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

private struct ArchivePage {
  let source: NativeValue<ArchivedSessionsPane>
  let context: NativeViewContext
  @NativeValue var selection: Set<String>
  @NativeValue var project: String?
  @NativeValue var retry: Int

  private var storedRetention: String? {
    get { context.settingsDefaults.string(forKey: ArchivedRetention.key) }
    nonmutating set { context.settingsDefaults.set(newValue, forKey: ArchivedRetention.key) }
  }

  private var shownProject: String? {
    let state = source.value
    if state.actions.selectArchiveProject != nil { return state.selectedProject }
    return project.flatMap { id in state.projects.contains { $0.id == id } ? id : nil }
  }

  var shown: [SessionSummary] {
    let state = source.value
    guard state.actions.selectArchiveProject == nil, let shownProject else { return state.sessions }
    return state.sessions.filter { state.info[$0.id]?.projectID == shownProject }
  }

  var protectedIDs: Set<String> {
    Set(source.value.info.compactMap { $0.value.canDelete ? nil : $0.key })
  }

  func controls(for sessions: [SessionSummary]) -> ArchivedSessionControls {
    let state = source.value
    let days = ArchivedRetention.days(storedRetention)
    let ids = sessions.compactMap { selection.contains($0.id) ? $0.id : nil }
    let deletable = ids.filter { state.info[$0]?.canDelete ?? true }
    let expired = ArchivedRetention.expired(sessions, info: state.info, days: days, now: .now)
    let empty = state.hasMore ? "No archived sessions on this page." : "No archived sessions."
    let location = state.hasMore ? "on loaded pages " : ""
    let expiredTitle = days.map {
      "\(count(expired.count)) \(location)past the \($0)-day retention"
    }
    return ArchivedSessionControls(
      retention: NativeValue(
        get: { ArchivedRetention.days(storedRetention) },
        set: { next in
          let text = next.map(String.init)
          if storedRetention != text { storedRetention = text }
        }),
      projects: state.projects,
      project: NativeValue(
        get: { shownProject },
        set: { id in
          if let select = source.value.actions.selectArchiveProject {
            select(source.value.projects.first { $0.id == id })
          } else {
            project = id
          }
        }),
      projectFailure: state.projectFailure, retry: { retry += 1 },
      emptyMessage: sessions.isEmpty ? empty : nil,
      expiredTitle: expired.isEmpty ? nil : expiredTitle, deleteExpired: confirmDelete(expired),
      allSelected: NativeValue(
        get: { !sessions.isEmpty && ids.count == sessions.count },
        set: { selection = $0 ? Set(sessions.map(\.id)) : [] }),
      selectionTitle: ids.isEmpty ? "Select all" : "\(ids.count) selected",
      unarchive: ids.isEmpty
        ? nil
        : source.value.actions.unarchive.map { restore in
          {
            selection = []
            restore(ids)
          }
        },
      delete: confirmDelete(deletable),
      deleteHelp: deletable.count < ids.count ? "Only your own sessions can be deleted." : nil)
  }

  func confirmDelete(_ ids: [String]) -> (() -> Void)? {
    guard !ids.isEmpty, source.value.actions.delete != nil else { return nil }
    return {
      context.confirm(
        "Delete \(count(ids.count))?",
        message: "Their history is deleted for everyone. This can't be undone.",
        accept: "Delete", destructive: true
      ) {
        let current = source.value
        let allowed = Set(
          current.sessions.lazy.filter { current.info[$0.id]?.canDelete != false }.map(\.id))
        let confirmed = ids.filter(allowed.contains)
        guard !confirmed.isEmpty else { return }
        selection.subtract(confirmed)
        current.actions.delete?(confirmed)
      }
    }
  }

  func unarchive(_ session: SessionSummary) {
    source.value.actions.unarchive?([session.id])
    source.value.actions.openSession?(session.id)
  }

  func selected(_ id: String) -> NativeValue<Bool> {
    NativeValue(
      get: { selection.contains(id) },
      set: { if $0 { selection.insert(id) } else { selection.remove(id) } })
  }

  private func count(_ sessions: Int) -> String {
    "\(sessions) session\(sessions == 1 ? "" : "s")"
  }
}

struct ArchivedSessionControls {
  let retention: NativeValue<Int?>
  let projects: [SettingChoice]
  let project: NativeValue<String?>
  let projectFailure: String?
  let retry: @MainActor () -> Void
  let emptyMessage: String?
  let expiredTitle: String?
  let deleteExpired: (() -> Void)?
  let allSelected: NativeValue<Bool>
  let selectionTitle: String
  let unarchive: (() -> Void)?
  let delete: (() -> Void)?
  let deleteHelp: String?
}

struct ArchivedGroup: Equatable {
  let label: String
  let sessions: [SessionSummary]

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

private final class ArchivedSessionsList: NativeSlot {
  private let page: ArchivePage
  private let changes = NativeObservation()
  private let defaults = SettingsDefaultsMonitor()
  private let discovery = NativeObservation()
  private var task: Task<Void, Never>?

  private var table: BoundControl<ArchivedSessionsTable>?
  #if os(macOS)
    private let header = NativeSlot(frame: .zero)
    private let body = NativeSlot(frame: .zero)
    private let more = NativeSlot(frame: .zero)
  #endif

  init(source: NativeValue<ArchivedSessionsPane>, in context: NativeViewContext) {
    page = ArchivePage(
      source: source, context: context,
      selection: .local([]), project: .local(nil), retry: .local(0))
    super.init(frame: .zero)
    #if os(macOS)
      let stack = NativeStack(spacing: 8)
      stack.append(header)
      stack.append(contentDivider(), fixed: 1)
      stack.append(body, share: 1)
      stack.append(more)
      content = stack
    #endif
    attachmentDidChange = { [weak self] attached in self?.discover(attached) }
    defaults.watch(context.settingsDefaults) { [weak self] in self?.refresh() }
    refresh()
  }

  deinit { task?.cancel() }

  private func discover(_ attached: Bool) {
    task?.cancel()
    discovery.cancel()
    guard attached else { return }
    discovery.bind { [page] in
      [page.source.value.revision, page.retry]
    } update: { [weak self] _ in
      guard let self else { return }
      task?.cancel()
      guard let scan = page.source.value.actions.discoverArchivedProjects else { return }
      task = Task {
        guard !Task.isCancelled else { return }
        await scan()
      }
    }
  }

  private func refresh() {
    changes.observe { [weak self] in
      guard let self else { return }
      let visible = page.shown
      let controls = page.controls(for: visible)
      show(ArchivedGroup.groups(visible, now: .now), controls)
    }
  }

  private func show(_ groups: [ArchivedGroup], _ controls: ArchivedSessionControls) {
    let source = page.source.value
    let context = page.context
    let restore: (@MainActor (SessionSummary) -> Void)? =
      source.actions.unarchive == nil ? nil : { @MainActor [page] in page.unarchive($0) }
    let remove: (@MainActor (String) -> Void)? =
      source.actions.delete == nil ? nil : { @MainActor [page] in page.confirmDelete([$0])?() }
    func mountTable(loadMore: (@MainActor () -> Void)?, header: ArchivedSessionControls?)
      -> BoundControl<ArchivedSessionsTable>
    {
      let model = ArchivedSessionsTable(
        groups: groups, selection: page.selection, protectedIDs: page.protectedIDs,
        select: { [page] in page.selected($0).value.toggle() }, restore: restore, remove: remove,
        loadMore: loadMore, header: header)
      if let table {
        table.apply(model, in: context)
        return table
      }
      let next = BoundControl(model, in: context)
      table = next
      return next
    }
    #if os(macOS)
      header.content = ArchiveHeader.make(controls, in: context)
      body.content =
        controls.emptyMessage.map { context.formDetail($0) }
        ?? mountTable(loadMore: nil, header: nil)
      more.content =
        source.hasMore
        ? source.actions.loadMoreArchived.map {
          ContentAction("Load More", in: context, action: $0)
        } : nil
    #else
      content = mountTable(
        loadMore: source.hasMore ? source.actions.loadMoreArchived : nil, header: controls)
    #endif
  }
}

#if os(macOS)
  private enum ArchiveHeader {
    static func make(_ header: ArchivedSessionControls, in context: NativeViewContext) -> NativeView
    {
      let form = SettingsColumn(in: context)
      form.stack.spacing = 8
      form.stack.append(
        form.choice(
          "Mark as expired after", identifier: "settings.archived.retention",
          selection: header.retention, choices: ArchivedRetention.choices,
          title: ArchivedRetention.title))
      if !header.projects.isEmpty {
        let choices = [String?.none] + header.projects.map { Optional($0.id) }
        form.stack.append(
          form.choice(
            "Project", identifier: "settings.archived.project",
            selection: header.project, choices: choices
          ) { id in
            header.projects.first { $0.id == id }?.title ?? "All projects"
          })
      }
      if let failure = header.projectFailure {
        let retry = ContentAction("Retry project list", in: context, action: header.retry)
        form.stack.append(ContentPair(context.formDetail(failure), retry))
      }
      if let title = header.expiredTitle {
        let delete = ContentAction("Delete Expired…", in: context) { header.deleteExpired?() }
        delete.isEnabled = context.isEnabled && header.deleteExpired != nil
        delete.identify("settings.archived.delete-expired")
        delete.contentTintColor = .systemRed
        let caption = contentCaption(title, symbol: "clock.badge.exclamationmark", in: context)
        form.stack.append(ContentPair(caption, delete))
      }
      if header.emptyMessage == nil {
        let select = ContentToggle(header.selectionTitle, isOn: header.allSelected, in: context)
        let restore = ContentAction("Unarchive", in: context) { header.unarchive?() }
        restore.isEnabled = context.isEnabled && header.unarchive != nil
        let delete = ContentAction("Delete…", in: context) { header.delete?() }
        delete.contentTintColor = .systemRed
        delete.isEnabled = context.isEnabled && header.delete != nil
        delete.toolTip = header.deleteHelp
        form.stack.append(context.settingsActions([restore, delete], leading: select))
      }
      form.apply(context)
      return form
    }
  }
#endif

// MARK: - ArchivedSessionsTable

enum ArchiveSectionID: Hashable {
  case header
  case date(String)
  case loadMore
}

enum ArchiveRowID: Hashable {
  case header
  case session(String)
  case loadMore
}

struct ArchivedSessionsTable: NativeControlConfiguration {
  let groups: [ArchivedGroup]
  let selection: Set<String>
  let protectedIDs: Set<String>
  let select: @MainActor (String) -> Void
  let restore: (@MainActor (SessionSummary) -> Void)?
  let remove: (@MainActor (String) -> Void)?
  let loadMore: (@MainActor () -> Void)?
  let header: ArchivedSessionControls?

  func makeCoordinator() -> Coordinator { Coordinator() }
  typealias Control = NativeListView<ArchiveSectionID, ArchiveRowID>
  func makeControl(context: Context) -> NativeListView<ArchiveSectionID, ArchiveRowID> {
    context.coordinator.list
  }

  func refresh(_ list: NativeListView<ArchiveSectionID, ArchiveRowID>, context: Context) {
    context.coordinator.apply(self, environment: context.environment)
  }

  @MainActor
  final class Coordinator {
    let list: NativeListView<ArchiveSectionID, ArchiveRowID>
    private var model: ArchivedSessionsTable?
    private var sessionsByID: [String: SessionSummary] = [:]
    private var environment = NativeViewContext()
    #if os(iOS)
      private var reveal: SettingsReveal?
    #endif

    init() {
      #if os(macOS)
        list = NativeListView(style: .plain, scrolls: true, rowHeight: .fixed(44))
      #else
        list = NativeListView(
          style: .insetGrouped, scrolls: true, rowHeight: .automatic(estimated: 70))
      #endif
      list.selectionMode = .none
      list.highlightStyle = .none
      list.preserveScrollAnchor = true
      list.isAnchorCandidate = {
        if case .session = $0 { return true }
        return false
      }
      list.allowsInnerControlFocus = true
      list.trailingSwipeActions = { [weak self] row in self?.rowActions(for: row) ?? [] }
      list.contextMenu = { [weak self] row in self?.rowActions(for: row) ?? [] }
      configurePlatform()
    }

    private func configurePlatform() {
      #if os(macOS)
        list.tableView.configureAccessibility(label: "Archived sessions")
        list.rowHeight = .measured(estimated: 44) { [weak self] row, width in
          guard let self, case .session(let id) = row, let session = sessionsByID[id], let model
          else { return 44 }
          return MacArchiveSessionCell.height(
            for: session, width: width, restore: model.restore != nil,
            delete: model.remove != nil && !model.protectedIDs.contains(id))
        }
        list.makeHeader = { _ in
          NativeLabel(
            "", font: .boldSystemFont(ofSize: NSFont.smallSystemFontSize), secondary: true,
            lines: 1)
        }
        list.configureHeader = { view, section in
          guard case .date(let label) = section, let field = view as? NativeLabel else { return }
          field.value = label
        }
        list.reuseID = { _ in "archive-session" }
        list.makeRow = { _ in MacArchiveSessionCell() }
        list.configureRow = { [weak self] view, row, _ in
          guard let self, case .session(let id) = row, let session = sessionsByID[id],
            let cell = view as? MacArchiveSessionCell, let model
          else { return }
          cell.apply(
            session, selected: model.selection.contains(id), restore: model.restore != nil,
            delete: model.remove != nil && !model.protectedIDs.contains(id),
            enabled: environment.isEnabled)
          cell.didSelect = { [weak self] in self?.performSelect(id) }
          cell.didRestore = { [weak self] in self?.performRestore(id) }
          cell.didDelete = { [weak self] in self?.performRemove(id) }
        }
      #else
        list.tableView.identify("archived-sessions-list")
        list.activationPolicy = .singleClick
        list.canSelect = { $0 == .loadMore }
        list.onActivate = { [weak self] row, _ in
          if row == .loadMore { self?.model?.loadMore?() }
        }
        list.reuseID = { row in
          switch row {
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
          self?.configureTouchCell(cell, row: row)
        }
      #endif
    }

    func apply(_ next: ArchivedSessionsTable, environment: NativeViewContext) {
      let previous = model
      model = next
      self.environment = environment
      sessionsByID = Dictionary(
        next.groups.flatMap(\.sessions).map { ($0.id, $0) },
        uniquingKeysWith: { first, _ in first })
      list.isEnabled = environment.isEnabled

      let nextSections = buildSections(for: next)
      let structureChanged = previous == nil || list.sections != nextSections
      if structureChanged {
        list.apply(sections: nextSections)
      } else {
        list.reconfigureVisible()
      }

      #if os(macOS)
        let heightsChanged =
          previous?.groups != next.groups
          || (previous?.remove == nil) != (next.remove == nil)
          || (previous?.restore == nil) != (next.restore == nil)
          || previous?.protectedIDs != next.protectedIDs
        if heightsChanged && !structureChanged { list.invalidateRowHeights() }
      #else
        let request = environment.settingsRevealRequest?.wrappedValue
        if request != reveal, request?.anchor == "settings.archived.retention" {
          list.reveal(.header, position: .top)
        }
        reveal = request
      #endif
    }

    private func buildSections(for model: ArchivedSessionsTable)
      -> [NativeListSection<ArchiveSectionID, ArchiveRowID>]
    {
      var sections: [NativeListSection<ArchiveSectionID, ArchiveRowID>] = []
      #if os(iOS)
        sections.append(NativeListSection(id: .header, rows: [.header]))
      #endif
      for group in model.groups {
        #if os(macOS)
          let header: NativeListHeader = .custom(reuseID: "archive-date", height: 30)
        #else
          let header: NativeListHeader = .title(group.label)
        #endif
        sections.append(
          NativeListSection(
            id: .date(group.label), header: header, rows: group.sessions.map { .session($0.id) }))
      }
      #if os(iOS)
        if model.loadMore != nil {
          sections.append(NativeListSection(id: .loadMore, rows: [.loadMore]))
        }
      #endif
      return sections
    }

    private func rowActions(for row: ArchiveRowID) -> [NativeListAction] {
      guard environment.isEnabled, let model, case .session(let id) = row, sessionsByID[id] != nil
      else { return [] }
      var actions: [NativeListAction] = []
      if model.remove != nil && !model.protectedIDs.contains(id) {
        actions.append(
          NativeListAction(
            title: "Delete\u{2026}", symbol: "trash", isDestructive: true
          ) { [weak self] in self?.performRemove(id) })
      }
      if model.restore != nil {
        actions.append(
          NativeListAction(title: "Unarchive", symbol: "tray.and.arrow.up") { [weak self] in
            self?.performRestore(id)
          })
      }
      return actions
    }

    private func performSelect(_ id: String) {
      if environment.isEnabled, sessionsByID[id] != nil { model?.select(id) }
    }

    private func performRestore(_ id: String) {
      if environment.isEnabled, let session = sessionsByID[id] { model?.restore?(session) }
    }

    private func performRemove(_ id: String) {
      if environment.isEnabled, sessionsByID[id] != nil, let model,
        !model.protectedIDs.contains(id)
      {
        model.remove?(id)
      }
    }

    #if os(iOS)
      private func configureTouchCell(_ cell: UITableViewCell, row: ArchiveRowID) {
        guard let model else { return }
        switch row {
        case .header:
          cell.selectionStyle = .none
          if let headerCell = cell as? TouchArchivedHeaderCell, let header = model.header {
            headerCell.show(header, environment: environment)
          }
        case .session(let id):
          cell.selectionStyle = .none
          guard let sessionCell = cell as? TouchArchivedSessionCell, let session = sessionsByID[id]
          else { return }
          let canDelete = model.remove != nil && !model.protectedIDs.contains(id)
          sessionCell.show(
            session, selected: model.selection.contains(id), enabled: environment.isEnabled,
            actions: .init(
              select: { [weak self] in self?.performSelect(id) },
              unarchive: model.restore == nil ? nil : { [weak self] in self?.performRestore(id) },
              delete: canDelete ? { [weak self] in self?.performRemove(id) } : nil))
        case .loadMore:
          cell.selectionStyle = .default
          var content = cell.defaultContentConfiguration()
          content.text = "Load More"
          content.textProperties.color = .tintColor
          cell.contentConfiguration = content
          cell.accessibilityTraits = .button
        }
      }
    #endif
  }
}
