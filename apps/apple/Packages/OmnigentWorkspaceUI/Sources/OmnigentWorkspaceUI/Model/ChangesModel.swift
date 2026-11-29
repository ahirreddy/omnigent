import Foundation
public import Observation

/// The changed-files list.
@Observable
public final class ChangesModel {
  private let source: any WorkspaceDataSource
  private var generation = 0

  /// The list.
  public private(set) var state: LoadState<ChangesList> = .idle
  /// The selected path.
  public var selection: String?

  /// A list over `source`.
  /// - Parameter source: Where changes come from.
  public init(source: any WorkspaceDataSource) {
    self.source = source
  }

  /// The host's available revision choices.
  public private(set) var features = WorkspaceComparisonFeatures()
  /// The displayed comparison choice.
  public private(set) var choice = WorkspaceComparisonChoice.automatic
  /// The active commit snapshot, or the ordinary changes listing.
  public private(set) var snapshot: WorkspaceComparisonResult?
  /// The reason Automatic is using the session's ordinary changes.
  public private(set) var fallback: String?
  private var discovered = false
  var onListingChanged: (() async -> Void)?

  func choose(_ choice: WorkspaceComparisonChoice) async {
    guard self.choice != choice else { return }
    self.choice = choice
    if let key = source.comparisonPreferenceKey, let bytes = try? JSONEncoder().encode(choice) {
      UserDefaults.standard.set(bytes, forKey: key)
    }
    snapshot = nil
    selection = nil
    state = .loading
    await reload()
  }

  func suggestions(commits: Bool) async throws(WorkspaceFailure) -> [WorkspaceRevision] {
    try await source.revisionSuggestions(commits: commits)
  }

  /// Ordinary changes or the precise active snapshot; unavailable comparisons stay unavailable.
  func fileDiff(_ path: String) async throws(WorkspaceFailure) -> FileDiff {
    if case .idle = state, source.comparisonPreferenceKey != nil { await load(notify: false) }
    if let snapshot { return try await snapshot.readDiff(path) }
    if case .failed(let error) = state { throw error }
    if choice != .automatic && choice != .workingCopy {
      throw WorkspaceFailure(.unavailable, message: "Wait for the selected comparison to load.")
    }
    return try await source.diff(path)
  }

  /// Re-reads the active comparison and ignores late answers from the previous choice.
  public func reload() async { await load(notify: true) }

  private func discover(_ current: Int) async throws(WorkspaceFailure) {
    if !discovered {
      let features = try await source.comparisonCapabilities()
      guard generation == current else { return }
      self.features = features
      discovered = true
      if let key = source.comparisonPreferenceKey,
        let bytes = UserDefaults.standard.data(forKey: key),
        let previous = try? JSONDecoder().decode(WorkspaceComparisonChoice.self, from: bytes)
      {
        choice = previous
      }
    }
  }

  private func readComparison(_ choice: WorkspaceComparisonChoice) async throws(WorkspaceFailure)
    -> (WorkspaceComparisonResult?, String?)
  {
    guard choice != .workingCopy, features.branchPoint || choice != .automatic else {
      return (nil, nil)
    }
    do throws(WorkspaceFailure) {
      guard features.branchPoint && (choice.base == nil || features.revisions) else {
        throw WorkspaceFailure(
          .unavailable, message: "This host does not offer the selected comparison.")
      }
      return (try await source.comparison(choice), nil)
    } catch {
      guard choice == .automatic, error.kind != .forbidden, error.kind != .notConnected else {
        throw error
      }
      return (nil, error.message)
    }
  }

  private func load(notify: Bool) async {
    generation += 1
    let current = generation
    if state.value == nil { state = .loading }
    do throws(WorkspaceFailure) {
      try await discover(current)
      guard current == generation else { return }
      let (listed, note) = try await readComparison(choice)
      let files: ChangesList
      if let listed { files = listed.files } else { files = try await source.changes() }
      guard generation == current else { return }
      snapshot = listed
      fallback = note
      state = .loaded(files)
      if let selection, !files.files.contains(where: { $0.path == selection }) {
        self.selection = nil
      }
    } catch {
      guard generation == current else { return }
      state = .failed(error)
      snapshot = nil
      fallback = nil
    }
    if notify { await onListingChanged?() }
  }

  /// Moves the selection `offset` files, clamped to the ends.
  /// - Parameter offset: Positive moves down.
  public func moveSelection(by offset: Int) {
    let files = state.value?.files ?? []
    guard !files.isEmpty else { return }
    guard let selection, let index = files.firstIndex(where: { $0.path == selection }) else {
      self.selection = files.first?.path
      return
    }
    self.selection = files[min(max(index + offset, 0), files.count - 1)].path
  }
}
