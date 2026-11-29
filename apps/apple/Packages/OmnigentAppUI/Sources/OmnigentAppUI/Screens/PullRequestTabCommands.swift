import OmnigentCoreFFI
import OmnigentStores
import OmnigentUIComponents

/// Only commands belonging to the currently displayed PR list or detail are dispatched.
enum PullRequestTabCommands: Equatable {
  case branch(BranchPullRequestMenuCommand)
  case stack(StackDiffMenuCommand)

  var entries: [PaletteEntry] {
    switch self {
    case .branch(let menu): menu.entries
    case .stack(let menu): menu.entries
    }
  }

  func perform(_ id: String) {
    switch self {
    case .branch(let menu): menu.perform(id)
    case .stack(let menu): menu.perform(id)
    }
  }
}

struct BranchPullRequestMenuCommand: Equatable {
  let panel: SessionPanelStore
  let scope: String
  let entries: [PaletteEntry]

  init?(_ panel: SessionPanelStore) {
    guard let scope = panel.branchChoiceScope, let result = panel.branchCandidates.value,
      result.candidates.count > 1 || result.hasMore
    else { return nil }
    self.panel = panel
    self.scope = scope
    let branch = panel.currentBranch ?? ""
    func entry(_ id: String, _ title: String) -> PaletteEntry {
      PaletteEntry(
        id: "branch-pr-" + id, title: title, detail: branch, symbol: "arrow.triangle.branch",
        keywords: ["branch", "pull request", "choose"], target: .pullRequestCommand(id))
    }
    if panel.declinedBranchCandidates {
      entries = [entry("again", "Choose this branch’s pull request again")]
    } else if panel.chosenBranchPullRequest == nil {
      entries =
        result.candidates.map {
          entry($0.url, "Choose #\($0.number) as this branch’s pull request")
        } + [entry("none", "This branch has none of these pull requests")]
    } else {
      return nil
    }
  }

  func perform(_ id: String) {
    guard scope == panel.branchChoiceScope, let menu = Self(panel),
      menu.entries.contains(where: { $0.target == .pullRequestCommand(id) })
    else { return }
    switch id {
    case "none": panel.chooseBranchPullRequest(nil)
    case "again": panel.forgetBranchChoice()
    default: panel.chooseBranchPullRequest(id)
    }
  }

  nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.panel === rhs.panel && lhs.scope == rhs.scope && lhs.entries == rhs.entries
  }
}
