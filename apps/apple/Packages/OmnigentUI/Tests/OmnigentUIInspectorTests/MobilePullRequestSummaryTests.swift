import Foundation
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents

#if os(iOS)
  import OmnigentViewTesting
  import UIKit
#else
  import AppKit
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
      var context = NativeViewContext()
      context.layoutWidth = regular ? .regular : .compact
      let host = summary().makeView(in: context)
      let window = try InProcessWindow(
        view: host, width: regular ? 800 : 320, height: 320,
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
      summary().update(host, in: context)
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
      func summary() -> PullRequestSummaryView {
        PullRequestSummaryView(
          state: state, extras: extras, open: nil,
          draft: NativeValue(get: { draft }, set: { draft = $0 }))
      }
      let host = summary().makeView(in: .init())
      let window = try InProcessWindow(view: host, width: 500, height: 650)
      defer { window.close() }
      await window.settle()
      let editor = try #require(window.views(UITextView.self).first { $0.isEditable })
      #expect(editor.becomeFirstResponder())
      await window.settle()
      #expect(editor.isFirstResponder)
      let intro = try #require(window.views(MobilePullRequestIntroCell.self).first)
      state.checksNote = "Reading"
      summary().update(host, in: .init())
      await window.settle()
      #expect(editor.isFirstResponder)
      #expect(window.views(MobilePullRequestIntroCell.self).first === intro)
      #expect(intro.face.subviews.last?.accessibilityLabel == "Reading")
      state.checksNote = "Finished"
      state.checks = [.init(bucket: .passed, count: 1, runs: [.init(name: "Build", url: nil)])]
      summary().update(host, in: .init())
      await window.settle()
      #expect(window.views(UITextView.self).contains { $0 === editor })
      #expect(editor.isFirstResponder)
      #expect(editor.text == "In progress")
    }
  #endif
}

extension MobilePullRequestSummaryTests {
  @MainActor
  @Test("Read-only sections reuse their labels, stack when narrow and mirror their order")
  func nativeIntroduction() throws {
    var state = PullRequestDetailViewState(
      url: "https://example.com/p/1", title: "Checks", numberLabel: "#1", status: .ready,
      context: "", providerName: "Provider")
    state.showsReviewers = true
    state.reviewers = [.init(id: "one", title: "Reviewer", detail: "Approved")]
    state.showsLabels = true
    state.labels = [.init(id: "fix", title: "Fix", color: 0xD7_3A_4A)]
    state.canEditLabels = true
    var extras = PullRequestPanelExtras()
    let summary = PullRequestSummaryView(state: state, extras: extras, open: nil)
    #expect(!summary.editsPeople)
    extras.actions.setLabel = { _, _ in }
    #expect(PullRequestSummaryView(state: state, extras: extras, open: nil).editsPeople)
    let view = PullRequestIntroView()
    var values = NativeViewContext()
    func layout(width: CGFloat) {
      view.show(summary.readOnlyPeople, in: values)
      view.frame = CGRect(x: 0, y: 0, width: width, height: view.height(for: width))
      #if os(macOS)
        view.layoutSubtreeIfNeeded()
      #else
        view.layoutIfNeeded()
      #endif
    }
    layout(width: 720)
    let rows = try #require(view.subviews as? [PullRequestIntroLine])
    try #require(rows.count == 4)
    #expect(rows[0].frame.maxX < rows[2].frame.minX && rows[3].isTag)
    #if os(macOS)
      #expect(rows[0].accessibilityRole()?.rawValue == "AXHeading")
      #expect(rows[1].accessibilityLabel() == "Reviewer, Approved")
    #else
      #expect(rows[0].accessibilityTraits.contains(.header))
      #expect(rows[1].accessibilityLabel == "Reviewer, Approved")
    #endif
    values.layoutDirection = .rightToLeft
    layout(width: 720)
    #expect(rows[0].frame.minX > rows[2].frame.maxX)
    layout(width: 130)
    #expect(rows[2].frame.minY > rows[1].frame.maxY)
    #expect(rows[3].frame.maxY == view.bounds.height)
    view.show(.checks(note: String(repeating: "Checking status. ", count: 5)), in: values)
    #expect(view.subviews.count == 2 && view.subviews.first === rows[0])
    #expect(view.height(for: 130) > view.height(for: 720))
  }
}
