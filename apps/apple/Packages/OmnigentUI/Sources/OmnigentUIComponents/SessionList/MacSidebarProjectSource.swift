#if os(macOS)
  import SwiftUI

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

    var pageRequest: PageRequest? {
      guard expanded, pages.load != nil, !pages.isLoading else { return nil }
      if !pages.isLoaded { return .first(project.id) }
      return pages.showsAll && pages.hasMore ? .remaining(project.id, memberCount) : nil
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
