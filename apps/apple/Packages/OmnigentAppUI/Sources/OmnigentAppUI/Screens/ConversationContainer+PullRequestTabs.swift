import OmnigentStores
import OmnigentUIComponents

extension ConversationContainer {
  func showPullRequestTab(_ url: String?) -> Bool {
    guard panel?.usesHostPullRequests == true, let open = tabRoutes?.openPullRequest else {
      return false
    }
    open(url)
    return true
  }
}
