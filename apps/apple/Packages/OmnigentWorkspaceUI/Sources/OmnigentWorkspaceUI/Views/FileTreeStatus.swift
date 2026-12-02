import Foundation

/// The tree's non-entry rows share their labels and actions across both native lists.
struct FileTreeStatus: Equatable {
  enum Action {
    case more, retry

    var title: String {
      switch self {
      case .more: String(localized: "Load more")
      case .retry: String(localized: "Retry")
      }
    }

    func perform(in directory: String, model: FileTreeModel) async {
      switch self {
      case .more: await model.loadMore(directory)
      case .retry: await model.retry(directory)
      }
    }
  }

  var text = ""
  var symbol: String?
  var action: Action?
  var loading = false

  init?(_ content: FileTreeModel.RowContent) {
    switch content {
    case .entry, .match: return nil
    case .loading:
      loading = true
      text = String(localized: "Loading")
    case .loadMore: action = .more
    case .empty: text = String(localized: "Empty folder")
    case .failure(let failure):
      symbol = failure.symbol
      text = failure.displayMessage
      action = .retry
    case .note(let note): text = note
    }
  }
}
