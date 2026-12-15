import Foundation
public import Observation
public import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Find controls for the conversation with keyboard focus.
@MainActor @Observable public final class TranscriptFind {
  var isPresented = false
  var query = ""
  var focusRequest = 0
  private(set) var matches: [String] = []
  private(set) var selected: String?
  private(set) var navigationRequest = 0
  private var searchedQuery = ""

  /// Open or refocus the field.
  /// - Parameter selection: Selection to search for when opening from the transcript.
  public func show(selection: String? = nil) {
    if let selection { query = selection }
    isPresented = true
    focusRequest += 1
  }

  /// Step to another matching row, wrapping at the ends.
  /// - Parameter forward: Move to the nextMatch match instead of the previous match.
  public func step(forward: Bool) {
    guard isPresented else {
      show()
      return
    }
    guard searchedQuery == query, !matches.isEmpty, let selected,
      let index = matches.firstIndex(of: selected)
    else { return }
    self.selected = matches[(index + (forward ? 1 : matches.count - 1)) % matches.count]
    navigationRequest += 1
  }

  func accept(_ ids: [String], for text: String) {
    guard isPresented, query == text else { return }
    matches = ids
    if searchedQuery != text || selected.map(ids.contains) != true {
      selected = ids.first
      if selected != nil { navigationRequest += 1 }
    }
    searchedQuery = text
  }

  func close() {
    isPresented = false
    matches = []
    selected = nil
  }

  /// Search the content displayed by a row, including a tool's detail text and attachment names.
  nonisolated static func matchingRows(_ rows: [Row], query: String) -> [String] {
    let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !needle.isEmpty else { return [] }
    var matches: [String] = []
    for row in rows where !row.isActivityOnly {
      if Task.isCancelled { break }
      func contains(_ text: String) -> Bool { text.localizedStandardContains(needle) }
      if contains(row.text) || row.attachments.contains(where: { contains($0.title) })
        || row.activity.map({ activity in
          contains(activity.title) || contains(activity.summary)
            || activity.details.contains { contains($0.text) || contains($0.title) }
        }) == true
      {
        matches.append(row.id)
      }
    }
    return matches
  }
}

extension NativeViewContext {
  /// The transcript or composer currently handling Edit > Find.
  public var transcriptFind: TranscriptFind? {
    get { self[TranscriptFindOption.self] }
    set { self[TranscriptFindOption.self] = newValue }
  }

  private enum TranscriptFindOption: NativeContextKey {
    static let defaultValue: TranscriptFind? = nil
  }
}

struct TranscriptFindBar {
  let find: TranscriptFind
  let state: ConversationViewState
  let liveRows: LiveTranscriptRows?
  let loadOlder: (() -> Void)?

  func makeView(in context: NativeViewContext) -> NativeView {
    FindRegion(self, in: context)
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? FindRegion)?.apply(self, in: context)
  }
}

private final class FindRegion: NativeSlot {
  private var input: TranscriptFindBar
  private var context: NativeViewContext
  private let observation = NativeObservation()
  private let field = NativeSlot(frame: .zero)
  private let result = NativeSlot(frame: .zero)
  private let previous: ContentAction
  private let nextMatch: ContentAction
  private var search: Task<Void, Never>?
  private var request: Request?
  private var lastPageStart: String?
  private var navigation: Int
  private var focusToken: Int?

  private struct Request: Equatable {
    var sessionID: String
    var query: String
    var revision: UInt64
    var historyReads: Int
    var hasMoreHistory: Bool
    var loadingHistory: Bool
  }

  init(_ input: TranscriptFindBar, in context: NativeViewContext) {
    self.input = input
    self.context = context
    let find = input.find
    navigation = find.navigationRequest
    previous = ContentAction("Previous Match", symbol: "chevron.up", iconOnly: true, in: context) {
      find.step(forward: false)
    }
    nextMatch = ContentAction("Next Match", symbol: "chevron.down", iconOnly: true, in: context) {
      find.step(forward: true)
    }
    super.init(frame: .zero)
    let line = NativeStack(
      .horizontal, spacing: 6, insets: .init(horizontal: 10, vertical: 5), alignment: .center)
    line.append(field, share: 1)
    line.append(result)
    line.append(previous)
    line.append(nextMatch)
    line.append(ContentAction("Done", in: context) { find.close() })
    content = line
    attachmentDidChange = { [weak self] mounted in
      guard let self else { return }
      if mounted { self.watch() } else { self.stop() }
    }
    refreshField()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func apply(_ input: TranscriptFindBar, in context: NativeViewContext) {
    self.input = input
    self.context = context
    if contentIsAttached { watch() }
  }

  private func refreshField() {
    let find = input.find
    let text = NativeValue(get: { find.query }, set: { find.query = $0 })
    #if os(macOS)
      field.mount(
        MacSearchField(
          text: text, placeholder: "Find in Conversation", identifier: "transcript-find-query",
          focusOnInsertion: true, dismiss: { find.close() }, focusToken: find.focusRequest,
          submit: { find.step(forward: true) }), in: context)
    #else
      if field.content == nil {
        let editor = ContentField("Find in Conversation", text: text, in: context)
        editor.identifyEditor("transcript-find-query")
        editor.onSubmit = { find.step(forward: true) }
        field.content = editor
      }
      if focusToken != find.focusRequest {
        focusToken = find.focusRequest
        (field.content as? ContentField)?.focusWhenShown()
      }
    #endif
  }

  private func stop() {
    observation.cancel()
    search?.cancel()
    search = nil
    request = nil
  }

  private func watch() {
    observation.observe { [weak self] in
      guard let self else { return }
      let find = input.find
      guard find.isPresented else {
        stop()
        return
      }
      refreshField()
      let state = input.liveRows?.applyingHistory(to: input.state) ?? input.state
      let snapshot = input.liveRows?.read() ?? (rows: state.rows, revision: state.revision)
      let updated = Request(
        sessionID: state.header.id, query: find.query, revision: snapshot.revision,
        historyReads: state.historyReads, hasMoreHistory: state.hasMoreHistory,
        loadingHistory: state.isLoadingHistory)
      if request != updated { start(updated, rows: snapshot.rows) }
      if navigation != find.navigationRequest {
        navigation = find.navigationRequest
        if let selected = find.selected {
          context.transcriptFocus?.focus(selected, in: state.header.id)
        }
      }
      updateResult()
    }
  }

  private func updateResult() {
    let find = input.find
    previous.isEnabled = !find.matches.isEmpty
    nextMatch.isEnabled = previous.isEnabled
    if find.query.isEmpty {
      result.content = nil
    } else if search != nil || request?.loadingHistory == true {
      result.content = LoadingCaptionView(title: "Searching")
    } else if let selected = find.selected, let index = find.matches.firstIndex(of: selected) {
      result.content = context.formDetail("\(index + 1) of \(find.matches.count)")
    } else {
      result.content = context.formDetail(
        request?.hasMoreHistory == true ? "No loaded matches" : "No matches")
    }
  }

  private func start(_ updated: Request, rows: [Row]) {
    search?.cancel()
    search = nil
    let changed = request?.query != updated.query || request?.sessionID != updated.sessionID
    if changed { lastPageStart = nil }
    request = updated
    guard !updated.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      input.find.accept([], for: updated.query)
      return
    }
    search = Task { [weak self] in
      if changed {
        do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
      }
      let worker = Task.detached(priority: .userInitiated) {
        TranscriptFind.matchingRows(rows, query: updated.query)
      }
      let matches = await withTaskCancellationHandler {
        await worker.value
      } onCancel: {
        worker.cancel()
      }
      guard !Task.isCancelled, let self, request == updated, input.find.query == updated.query
      else { return }
      search = nil
      input.find.accept(matches, for: updated.query)
      updateResult()
      if updated.hasMoreHistory, !updated.loadingHistory, let start = rows.first?.id,
        lastPageStart != start, let loadOlder = input.loadOlder
      {
        lastPageStart = start
        loadOlder()
      }
    }
  }
}
