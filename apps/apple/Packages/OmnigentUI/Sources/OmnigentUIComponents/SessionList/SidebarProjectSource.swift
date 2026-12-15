/// Only visible or expanded folders need to resolve their members.
struct ListedProject {
  let folder: ProjectFolder?
  let entries: [ProjectFolderEntry]
  private let build: () -> ProjectFolder

  init(expanded: Bool, composing: Bool, build: @escaping () -> ProjectFolder) {
    self.build = build
    folder = expanded ? build() : nil
    entries = folder?.entries ?? ProjectFolderEntry.collapsed(isComposing: composing)
  }

  func resolve() -> ProjectFolder { folder ?? build() }
}

extension SidebarView {
  func listedProject(_ project: SessionProject, index: SidebarFamilies.Index, expanded: Bool)
    -> ListedProject
  {
    ListedProject(expanded: expanded, composing: composing(in: project)) {
      projectGroup(project, index: index)
    }
  }
}

struct SidebarProjectSource {
  let project: SessionProject
  let expanded: Bool
  let composing: Bool
  let opensBoard: Bool
  let memberCount: Int
  let pages: ProjectFolderPages
  let marker: SidebarHiddenMarker?
  let menu: ProjectMenu
  let toggle: () -> Void
  let drop: (SidebarDragItem) -> Bool

  var box: SidebarBoxPart { expanded || composing ? .top : .single }

  enum PageRequest: Equatable {
    case first(String)
    case remaining(String, Int)
  }

  /// A visible header schedules one load, even if it is rebound or reopened before the next turn.
  final class Pager {
    private var request: PageRequest?
    private var load: (() -> Void)?
    private var task: Task<Void, Never>?

    deinit { task?.cancel() }

    func update(_ source: SidebarProjectSource?) {
      load = source?.pages.load
      let next = source?.pageRequest
      if source?.pages.isLoading == true {
        task?.cancel()
        request = next
        return
      }
      guard next != request else { return }
      task?.cancel()
      request = next
      guard next != nil else { return }
      task = Task { @MainActor [weak self] in
        guard !Task.isCancelled else { return }
        self?.load?()
      }
    }
  }

  private var pageRequest: PageRequest? {
    guard expanded, pages.load != nil else { return nil }
    if !pages.isLoaded { return .first(project.id) }
    return pages.showsAll && pages.hasMore && !pages.isLoading
      ? .remaining(project.id, memberCount) : nil
  }
}

extension ProjectFolder {
  var nativeHeader: SidebarProjectSource {
    SidebarProjectSource(
      project: project, expanded: isExpanded, composing: isComposing, opensBoard: boardsEnabled,
      memberCount: sessions.count, pages: pages, marker: folderMarker, menu: folderMenu,
      toggle: toggle, drop: drop)
  }
}
