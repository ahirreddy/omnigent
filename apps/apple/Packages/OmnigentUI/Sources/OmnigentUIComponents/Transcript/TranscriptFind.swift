public import SwiftUI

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
  /// - Parameter forward: Move to the next match instead of the previous match.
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

extension FocusedValues {
  /// The transcript or composer currently handling Edit > Find.
  @Entry public var transcriptFind: TranscriptFind?
}

/// Keeps the rows unobserved by Find until the user opens it.
struct TranscriptFindPresentation: ViewModifier {
  let state: ConversationViewState
  let liveRows: LiveTranscriptRows?
  let loadOlder: (() -> Void)?
  let showsTerminal: Bool
  @Environment(\.isActiveTabPane) private var active
  @Environment(\.isTabContentHidden) private var hidden
  @State private var find = TranscriptFind()

  func body(content: Content) -> some View {
    content
      .safeAreaInset(edge: .top, spacing: 0) {
        if find.isPresented, !hidden, !showsTerminal {
          TranscriptFindBar(find: find, state: state, liveRows: liveRows, loadOlder: loadOlder)
        }
      }
      .focusedValue(\.transcriptFind, active && !hidden && !showsTerminal ? find : nil)
  }
}

struct TranscriptFindBar: View {
  @Bindable var find: TranscriptFind
  let state: ConversationViewState
  let liveRows: LiveTranscriptRows?
  let loadOlder: (() -> Void)?
  @Environment(\.transcriptFocus) private var focus
  @State private var lastPageStart: String?
  @State private var isSearching = false
  @State private var submittedQuery = ""

  private struct Request: Equatable {
    var sessionID: String
    var query: String
    var revision: UInt64
    var historyReads: Int
    var hasMoreHistory: Bool
    var loadingHistory: Bool
  }

  var body: some View {
    let snapshot = liveRows?.read() ?? (rows: state.rows, revision: state.revision)
    let request = Request(
      sessionID: state.header.id, query: submittedQuery, revision: snapshot.revision,
      historyReads: state.historyReads, hasMoreHistory: state.hasMoreHistory,
      loadingHistory: state.isLoadingHistory)
    return HStack {
      #if os(macOS)
        MacSearchField(
          text: $find.query, placeholder: "Find in Conversation",
          identifier: "transcript-find-query",
          focusOnInsertion: true, dismiss: { find.close() }, focusToken: find.focusRequest,
          submit: { find.step(forward: true) })
      #else
        TextField("Find in Conversation", text: $find.query).onSubmit { find.step(forward: true) }
      #endif
      if !find.query.isEmpty {
        if isSearching || state.isLoadingHistory {
          ProgressView().controlSize(.mini).accessibilityLabel("Searching")
        }
        if let selected = find.selected, let index = find.matches.firstIndex(of: selected) {
          Text("\(index + 1) of \(find.matches.count)").monospacedDigit()
        } else if !isSearching, !state.isLoadingHistory {
          Text(state.hasMoreHistory ? "No loaded matches" : "No matches")
        }
      }
      Group {
        Button("Previous Match", systemImage: "chevron.up") { find.step(forward: false) }
        Button("Next Match", systemImage: "chevron.down") { find.step(forward: true) }
      }
      .labelStyle(.iconOnly).disabled(find.matches.isEmpty)
      Button("Done") { find.close() }
    }
    .controlSize(.small).padding(.horizontal, 10).padding(.vertical, 5).background(.bar)
    .onChange(of: find.navigationRequest) {
      if let id = find.selected { focus?.focus(id, in: state.header.id) }
    }
    .task(id: find.query) {
      let text = find.query
      if !text.isEmpty {
        do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
      }
      lastPageStart = nil
      submittedQuery = text
    }
    #if os(macOS)
      .onExitCommand { find.close() }
    #endif
    .task(id: request) {
      guard !request.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        find.accept([], for: request.query)
        isSearching = false
        return
      }
      isSearching = true
      let search = Task.detached(priority: .userInitiated) {
        TranscriptFind.matchingRows(snapshot.rows, query: request.query)
      }
      let matches = await withTaskCancellationHandler {
        await search.value
      } onCancel: {
        search.cancel()
      }
      guard !Task.isCancelled, find.query == request.query else { return }
      isSearching = false
      find.accept(matches, for: request.query)
      if state.hasMoreHistory, !state.isLoadingHistory, let start = snapshot.rows.first?.id,
        lastPageStart != start, let loadOlder
      {
        lastPageStart = start
        loadOlder()
      }
    }
  }
}
