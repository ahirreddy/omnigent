import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The checked-out branch's candidates, a read-only PR lookup and provider list sorts.
struct PullRequestDiscoveryControl {
  let panel: SessionPanelStore
  let open: @MainActor (String) -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    let column = NativeStack(spacing: 6)
    let row = NativeStack(.horizontal, spacing: 8)
    if panel.servesPullRequestMethod("LookupPullRequest") {
      let search = PullRequestLookup(control: self, context: context)
      let button = ContentAction("Find pull request…", symbol: "magnifyingglass", in: context) {}
      button.invoke = { [weak button] in
        if let button { search.present(from: button) }
      }
      row.append(button)
    }
    if !panel.listStats.isEmpty { row.append(sortMenu(in: context)) }
    if !row.subviews.isEmpty { column.append(row) }
    switch panel.branchCandidates {
    case .failed:
      column.append(
        ContentAction("Check branch again", in: context) {
          Task { await panel.reloadPullRequests() }
        })
    case .loaded(let result):
      if let branch = panel.currentBranch, result.candidates.count > 1 || result.hasMore {
        let title =
          panel.declinedBranchCandidates
          ? "Choose a pull request for \(branch)" : "Pull request for \(branch)"
        column.append(
          contentMenu(title, symbol: "chevron.down", iconOnly: false, in: context) {
            branchEntries
          })
      }
    default: break
    }
    let menu = BranchPullRequestMenuCommand(panel).map(PullRequestTabCommands.branch)
    return ReviewMenuAnchor(column, menu: menu, in: context)
  }

  private func sortMenu(in context: NativeViewContext) -> NativeView {
    let orders: [PullRequestListOrder] = [.session, .diff, .updated]
    func label(_ order: PullRequestListOrder) -> String {
      switch order {
      case .session: "Session order"
      case .diff: "Diff size"
      case .updated: "Last updated"
      }
    }
    let button = contentMenu(
      label(panel.listOrder), symbol: "arrow.up.arrow.down", iconOnly: false, in: context
    ) {
      orders.map { order in
        .action(
          .init(title: label(order), symbol: order == panel.listOrder ? "checkmark" : nil) {
            panel.listOrder = order
          })
      }
    }
    button.describeContent("Sort, " + label(panel.listOrder))
    return button
  }

  private var branchEntries: [TabMenuEntry] {
    guard let result = panel.branchCandidates.value else { return [] }
    var entries: [TabMenuEntry] = []
    if result.hasMore {
      entries.append(
        .action(.init(title: "The host listed only the latest pull requests.", enabled: false) {}))
    }
    for row in result.candidates {
      entries.append(
        .action(
          .init(title: "#\(row.number) \(row.title)") { panel.chooseBranchPullRequest(row.url) }))
    }
    entries.append(
      .action(.init(title: "None of these pull requests") { panel.chooseBranchPullRequest(nil) }))
    if panel.declinedBranchCandidates || panel.chosenBranchPullRequest != nil {
      entries.append(.action(.init(title: "Clear branch choice") { panel.forgetBranchChoice() }))
    }
    return entries
  }
}

private final class PullRequestLookup {
  let control: PullRequestDiscoveryControl
  let context: NativeViewContext
  private let popover = PullRequestPopover()
  private let result = NativeSlot()
  private let find: ContentAction
  private var input = ""
  private var pending: Task<Void, Never>?

  init(control: PullRequestDiscoveryControl, context: NativeViewContext) {
    self.control = control
    self.context = context
    find = ContentAction("Find", in: context) {}
    find.isEnabled = false
    find.invoke = { [weak self] in self?.search() }
  }

  func present(from button: NativeView) {
    let prompt = "Pull request URL or #number"
    let field = ContentField(prompt, value: input, in: context) { [weak self] input in
      self?.pending?.cancel()
      self?.pending = nil
      self?.input = input
      self?.result.content = nil
      self?.find.isEnabled = !input.isEmpty
    }
    field.onSubmit = { [weak self] in self?.search() }
    let form = NativeStack(
      spacing: 8, insets: ContentInsets(horizontal: 14, vertical: 14), views: [field, find, result])
    popover.present(
      form, size: CGSize(width: 360, height: 166), from: button, compact: true, in: context)
    field.focus()
  }

  private func search() {
    guard !input.isEmpty, pending == nil else { return }
    find.isEnabled = false
    result.content = contentCaption("Finding pull request…", symbol: "magnifyingglass", in: context)
    pending = Task { [weak self, control, input, context] in
      let view: NativeView
      do {
        let row = try await control.panel.findPullRequest(input)
        view = ContentAction("Open #\(row.number) \(row.title)", in: context) { [weak self] in
          self?.popover.close()
          control.open(row.url)
        }
      } catch {
        view = contentCaption(
          (error as? CoreError)?.message ?? error.localizedDescription,
          symbol: "exclamationmark.triangle", in: context)
      }
      guard !Task.isCancelled, let self else { return }
      self.pending = nil
      self.result.content = view
      self.find.isEnabled = true
    }
  }
}
