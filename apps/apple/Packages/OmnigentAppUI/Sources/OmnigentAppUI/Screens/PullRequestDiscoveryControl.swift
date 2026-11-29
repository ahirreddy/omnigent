import OmnigentCoreFFI
import OmnigentStores
import SwiftUI

/// The checked-out branch's candidates, a read-only PR lookup and provider list sorts.
struct PullRequestDiscoveryControl: View {
  let panel: SessionPanelStore
  let open: @MainActor (String) -> Void
  @Environment(\.reviewTabID) private var tabID
  @State private var finding = false
  @State private var input = ""
  @State private var found: DiscoveredPullRequest?
  @State private var failure: String?
  @State private var searching = false
  @State private var searchGeneration = 0

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        if panel.servesPullRequestMethod("LookupPullRequest") {
          Button("Find pull request…", systemImage: "magnifyingglass") { finding = true }
            .popover(isPresented: $finding) { lookup }
        }
        if !panel.listStats.isEmpty {
          Picker("Sort", selection: Bindable(panel).listOrder) {
            Text("Session order").tag(PullRequestListOrder.session)
            Text("Diff size").tag(PullRequestListOrder.diff)
            Text("Last updated").tag(PullRequestListOrder.updated)
          }.pickerStyle(.menu)
        }
      }
      switch panel.branchCandidates {
      case .failed:
        Button("Check branch again") { Task { await panel.reloadPullRequests() } }
      case .loaded(let result):
        if let branch = panel.currentBranch, result.candidates.count > 1 || result.hasMore {
          Menu(
            panel.declinedBranchCandidates
              ? "Choose a pull request for \(branch)" : "Pull request for \(branch)"
          ) {
            if result.hasMore { Text("The host listed only the latest pull requests.") }
            ForEach(result.candidates, id: \.url) { row in
              Button("#\(row.number) \(row.title)") { panel.chooseBranchPullRequest(row.url) }
            }
            Button("None of these pull requests") { panel.chooseBranchPullRequest(nil) }
            if panel.declinedBranchCandidates || panel.chosenBranchPullRequest != nil {
              Button("Clear branch choice") { panel.forgetBranchChoice() }
            }
          }
        }
      default: EmptyView()
      }
    }.controlSize(.small)
      .preference(key: PullRequestTabCommandsPreference.self, value: branchCommands)
  }

  private var branchCommands: [String: PullRequestTabCommands] {
    guard let tabID, let command = BranchPullRequestMenuCommand(panel) else { return [:] }
    return [tabID: .branch(command)]
  }

  private var lookup: some View {
    VStack(alignment: .leading, spacing: 8) {
      TextField("Pull request URL or #number", text: $input).onSubmit(search)
      HStack {
        Button("Find", action: search).disabled(searching || input.isEmpty)
        if searching { ProgressView().controlSize(.small) }
      }
      if let failure { Text(failure).foregroundStyle(.secondary) }
      if let found {
        Button("Open #\(found.number) \(found.title)") {
          finding = false
          open(found.url)
        }
      }
    }.padding().frame(minWidth: 300)
      .onChange(of: input) { _, _ in
        searchGeneration += 1
        found = nil
        failure = nil
        searching = false
      }
  }

  private func search() {
    guard !input.isEmpty else { return }
    searchGeneration += 1
    let generation = searchGeneration
    let query = input
    found = nil
    failure = nil
    searching = true
    Task {
      do {
        let row = try await panel.findPullRequest(query)
        if generation == searchGeneration { found = row }
      } catch {
        if generation == searchGeneration {
          failure = (error as? CoreError)?.message ?? error.localizedDescription
        }
      }
      if generation == searchGeneration { searching = false }
    }
  }
}
