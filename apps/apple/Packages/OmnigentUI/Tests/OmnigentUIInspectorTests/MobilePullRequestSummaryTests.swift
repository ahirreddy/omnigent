import Foundation
import Testing

@testable import OmnigentUIComponents

#if os(iOS)
  import OmnigentViewTesting
  import SwiftUI
  import UIKit
#endif

struct MobilePullRequestSummaryTests {
  @Test func duplicateJobsKeepAnOccurrenceWhenAnotherBucketFinishes() throws {
    let build = PullRequestCheckGroup.Run(
      name: "Build", url: URL(string: "https://example.com/build"))
    let unavailable = PullRequestCheckGroup.Run(name: "Build", url: nil)
    let pending = PullRequestCheckGroup(bucket: .pending, count: 2, runs: [build, build])
    let completed = PullRequestCheckGroup(
      bucket: .passed, count: 5, runs: [unavailable, build, build])
    let pendingRows = PullRequestCheckRow.jobs(in: pending)
    let passedRows = PullRequestCheckRow.jobs(in: completed)
    #expect(Set(passedRows).count == 3)
    #expect(
      PullRequestCheckRow.visible(in: [pending, completed], expanded: [.pending])
        == [.group(.pending)] + pendingRows + [.group(.passed)])
    #expect(pendingRows[1].restored(in: [completed], expanded: [.passed]) == passedRows[2])
    #expect(pendingRows[1].restored(in: [completed], expanded: []) == .group(.passed))
    #expect(passedRows[0].job?.url == nil)
  }

  #if os(iOS)
    @Test(arguments: [false, true])
    @MainActor func mountedJobsRecycleAndActivateAfterRegrouping(regular: Bool) async throws {
      let target = PullRequestCheckGroup.Run(
        name: "Build", url: URL(string: "https://example.com/runs/target"))
      let jobs = Self.jobs()
      var state = PullRequestDetailViewState(
        url: "https://example.com/p/1", title: "Checks", numberLabel: "#1", status: .ready,
        context: "", providerName: "Provider")
      state.checks = [
        .init(bucket: .pending, count: 1, runs: [target]),
        .init(bucket: .passed, count: jobs.count, runs: jobs),
      ]
      var opened: [URL] = []
      func summary() -> PullRequestSummaryView {
        PullRequestSummaryView(state: state, extras: .init(), open: { opened.append($0) })
      }
      let host = UIHostingController(rootView: summary())
      let window = try InProcessWindow(
        controller: host, width: regular ? 800 : 320, height: 320,
        horizontalSizeClass: regular ? .regular : .compact)
      defer { window.close() }
      await window.settle()
      let table = try #require(
        window.views(UITableView.self).first { $0.delegate is MobilePullRequestSummaryController })
      func path(_ index: Int) -> IndexPath { IndexPath(row: index, section: 1) }
      let delegate = try #require(table.delegate)
      try await expandGroups(in: table, window: window)

      let long = path(54)
      table.scrollToRow(at: long, at: .middle, animated: false)
      await window.settle()
      #expect(table.rectForRow(at: long).height > table.rectForRow(at: path(53)).height)
      #expect(table.cellForRow(at: long)?.accessibilityLabel == jobs[51].name)
      table.scrollToRow(at: path(1), at: .top, animated: false)
      await window.settle()
      table.selectRow(at: path(1), animated: false, scrollPosition: .none)
      state.checks = [.init(bucket: .passed, count: jobs.count + 1, runs: jobs + [target])]
      host.rootView = summary()
      await window.settle()
      let selected = try #require(table.indexPathForSelectedRow)
      #expect(selected == path(201))
      let selectedCell = try #require(table.cellForRow(at: selected))
      #expect(selectedCell.accessibilityLabel == target.name)
      #expect(delegate.tableView?(table, canPerformPrimaryActionForRowAt: selected) == true)
      delegate.tableView?(table, performPrimaryActionForRowAt: selected)
      let url = try #require(target.url)
      #expect(opened == [url])
      #expect(table.visibleCells.count < 40)
    }

    @MainActor private func expandGroups(in table: UITableView, window: InProcessWindow)
      async throws
    {
      func path(_ row: Int) -> IndexPath { IndexPath(row: row, section: 1) }
      let pending = try #require(table.cellForRow(at: path(0)))
      #expect(pending.accessibilityValue == "Collapsed" && pending.accessibilityActivate())
      await window.settle()
      table.delegate?.tableView?(table, performPrimaryActionForRowAt: path(2))
      await window.settle()
      #expect(table.numberOfRows(inSection: 1) == 203 && table.visibleCells.count < 40)
      let disabled = try #require(table.cellForRow(at: path(3)))
      #expect(
        disabled.accessibilityTraits.contains(.notEnabled) && !disabled.accessibilityActivate())
    }

    private static func jobs() -> [PullRequestCheckGroup.Run] {
      (0..<200).map { index in
        PullRequestCheckGroup.Run(
          name: index == 51 ? String(repeating: "Verification target ", count: 24) : "Build",
          url: index == 0 ? nil : URL(string: "https://example.com/runs/\(index)"))
      }
    }

    @Test @MainActor func aCheckRefreshKeepsTheDescriptionEditorFocused() async throws {
      var state = PullRequestDetailViewState(
        url: "https://example.com/p/1", title: "Checks", numberLabel: "#1", status: .ready,
        context: "", providerName: "Provider")
      state.canEditDetails = true
      state.body = "Original"
      state.checksNote = "Checking"
      var extras = PullRequestPanelExtras()
      extras.actions.editDetails = { _, _, completed in completed(true) }
      var draft: PullRequestDescriptionDraft? = .init(original: "Original", body: "In progress")
      let source = EditorSource(state)
      let host = UIHostingController(
        rootView: EditingSummary(
          source: source, extras: extras, draft: Binding(get: { draft }, set: { draft = $0 })))
      let window = try InProcessWindow(controller: host, width: 500, height: 650)
      defer { window.close() }
      await window.settle()
      let editor = try #require(window.views(UITextView.self).first { $0.isEditable })
      #expect(editor.becomeFirstResponder())
      await window.settle()
      #expect(editor.isFirstResponder)
      source.state.checksNote = "Reading"
      await window.settle()
      #expect(editor.isFirstResponder)
      state.checksNote = "Finished"
      state.checks = [.init(bucket: .passed, count: 1, runs: [.init(name: "Build", url: nil)])]
      source.state = state
      await window.settle()
      #expect(window.views(UITextView.self).contains { $0 === editor })
      #expect(editor.isFirstResponder)
      #expect(editor.text == "In progress")
    }
  #endif
}

#if os(iOS)
  @MainActor @Observable private final class EditorSource {
    var state: PullRequestDetailViewState
    init(_ state: PullRequestDetailViewState) { self.state = state }
  }

  private struct EditingSummary: View {
    let source: EditorSource
    let extras: PullRequestPanelExtras
    @Binding var draft: PullRequestDescriptionDraft?

    var body: some View {
      PullRequestSummaryView(state: source.state, extras: extras, open: nil, draft: $draft)
    }
  }
#endif
