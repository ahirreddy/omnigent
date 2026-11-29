import OmnigentCoreFFI
import OmnigentStores
import OmnigentUIComponents
import SwiftUI

/// The previous-member comparison is available only for a confirmed, complete provider stack.
struct PullRequestStackBaseControl: View {
  let panel: SessionPanelStore
  let basis: PullRequestStackDiffBasis

  var body: some View {
    HStack {
      Picker(
        "Diff base", selection: Binding(get: { panel.stackDiffChoice }, set: panel.chooseStackDiff)
      ) {
        ForEach(PullRequestStackDiffChoice.allCases, id: \.self) { choice in
          Text(choice.title).tag(choice)
        }
      }.pickerStyle(.menu).fixedSize()
      if let notice = panel.stackDiffNotice {
        Text(notice).font(.caption)
        Button("Reload") { Task { await panel.loadStackDiff(reload: true) } }
      } else if panel.activeStackPatch != nil {
        Text("Changes after #\(basis.parentNumber)").font(.caption)
        if let count = panel.reviewThreads.value?.threads.count, count > 0 {
          Button(
            count == 1 ? "1 conversation in All changes" : "\(count) conversations in All changes"
          ) {
            panel.chooseStackDiff(.all)
          }.buttonStyle(.borderless)
        }
      }
      Spacer()
    }.padding(.horizontal, 8)
  }
}

struct StackDiffMenuCommand: Equatable {
  let panel: SessionPanelStore
  let basis: PullRequestStackDiffBasis
  let selected: PullRequestStackDiffChoice

  var entries: [PaletteEntry] {
    PullRequestStackDiffChoice.allCases.filter { $0 != selected }.map { choice in
      let label =
        switch choice {
        case .automatic: "Choose the pull request diff automatically"
        case .previous: "Show only this pull request’s changes"
        case .all: "Show all of the pull request’s changes"
        }
      return PaletteEntry(
        id: "pr-stack-diff-" + choice.rawValue, title: label,
        detail: "Stack · #\(basis.parentNumber)", symbol: "square.stack.3d.up",
        keywords: ["stack", "diff", "base", "previous", "parent"],
        target: .pullRequestCommand(choice.rawValue))
    }
  }

  func perform(_ value: String) {
    guard basis == panel.stackDiffBasis, let choice = PullRequestStackDiffChoice(rawValue: value)
    else { return }
    panel.chooseStackDiff(choice)
  }

  nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.panel === rhs.panel && lhs.basis == rhs.basis && lhs.selected == rhs.selected
  }
}

struct PullRequestTabCommandsPreference: PreferenceKey {
  static var defaultValue: [String: PullRequestTabCommands] { [:] }
  static func reduce(
    value: inout [String: PullRequestTabCommands], nextValue: () -> [String: PullRequestTabCommands]
  ) {
    value.merge(nextValue(), uniquingKeysWith: { _, current in current })
  }
}
