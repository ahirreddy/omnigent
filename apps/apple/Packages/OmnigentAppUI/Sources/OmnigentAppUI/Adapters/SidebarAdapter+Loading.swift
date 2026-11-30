import OmnigentStores
import OmnigentUIComponents

extension SidebarAdapter {
  /// Load more and each folder's pages.
  static func paging(_ paging: SessionListPaging) -> SidebarPaging {
    let projects = paging.projects
    return SidebarPaging(
      hasMore: paging.hasMore, isLoading: paging.isLoading,
      loadedProjects: Set(projects.filter { $0.value.isLoaded }.keys),
      projectsWithMore: Set(projects.filter { $0.value.isLoaded && $0.value.hasMore }.keys),
      loadingProjects: Set(projects.filter { $0.value.isLoading }.keys))
  }

  static func phase(_ list: SessionListStore) -> SessionListPhase {
    if let error = list.lastError, !list.isLoaded || !error.isConnectivityProblem {
      return .failed(message: error.message)
    }
    return list.isLoaded ? .loaded : .loading
  }
}
