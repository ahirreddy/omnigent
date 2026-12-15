import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The previous-member comparison is available only for a confirmed, complete provider stack.
struct PullRequestStackBaseControl {
  let panel: SessionPanelStore
  let basis: PullRequestStackDiffBasis

  func makeView(in context: NativeViewContext) -> NativeView {
    let line = NativeStack(.horizontal, spacing: 8, insets: .init(horizontal: 8, vertical: 0))
    line.append(contentLabel("Diff base", font: context.font(.body)))
    let picker = contentMenu(
      panel.stackDiffChoice.title, symbol: "chevron.up.chevron.down", iconOnly: false, in: context
    ) {
      PullRequestStackDiffChoice.allCases.map { choice in
        .action(
          .init(title: choice.title, symbol: choice == panel.stackDiffChoice ? "checkmark" : nil) {
            panel.chooseStackDiff(choice)
          })
      }
    }
    line.append(picker)
    if let notice = panel.stackDiffNotice {
      line.append(contentLabel(notice, font: context.font(.caption1)), share: 1)
      line.append(
        ContentAction("Reload", in: context) { Task { await panel.loadStackDiff(reload: true) } })
    } else if panel.activeStackPatch != nil {
      line.append(
        contentLabel("Changes after #\(basis.parentNumber)", font: context.font(.caption1)),
        share: 1)
      if let count = panel.reviewThreads.value?.threads.count, count > 0 {
        let title =
          count == 1 ? "1 conversation in All changes" : "\(count) conversations in All changes"
        line.append(ContentAction(title, in: context) { panel.chooseStackDiff(.all) })
      }
    }
    return line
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
