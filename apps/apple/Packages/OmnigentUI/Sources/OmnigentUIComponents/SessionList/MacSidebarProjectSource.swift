#if os(macOS)
  import SwiftUI

  @MainActor final class MacSidebarProjectRow {
    struct Closed: Equatable {
      let id: String
      let composes: Bool
      let opensBoard: Bool
      let selected: Bool
    }
    let closed: Closed?
    let source: () -> MacSidebarProjectSource

    init(closed: Closed?, source: @escaping () -> MacSidebarProjectSource) {
      self.closed = closed
      self.source = source
    }
  }

  struct MacSidebarProjectSource {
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

      func update(_ source: MacSidebarProjectSource?) {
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
    var nativeHeader: MacSidebarProjectSource {
      MacSidebarProjectSource(
        project: project, expanded: isExpanded, composing: isComposing, opensBoard: boardsEnabled,
        memberCount: sessions.count, pages: pages, marker: folderMarker, menu: folderMenu,
        toggle: toggle, drop: drop)
    }
  }
#endif
