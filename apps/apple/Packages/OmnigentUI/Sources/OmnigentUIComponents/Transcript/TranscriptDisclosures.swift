import Foundation
import Observation
import OmnigentPlatform

/// The reader's open and closed choices for the transcript's folds, by the id of what each
/// fold opens. The table transcript keeps them here: its cells are reused for other rows, and a
/// row shown again in another cell starts its views afresh. Each choice is observed on its own,
/// so a fold the reader opens renders that fold alone.
@MainActor
@Observable
final class TranscriptDisclosures {
  /// One fold's choice.
  @MainActor
  @Observable
  final class Choice {
    // `nil` until the reader chooses: the fold follows its row (open while live, say).
    // swiftlint:disable:next discouraged_optional_boolean
    var isExpanded: Bool?
  }

  private enum ReasoningTime {
    case started(Date)
    case finished(TimeInterval)
  }

  @ObservationIgnored private var reasoning: [String: ReasoningTime] = [:]
  @ObservationIgnored private var choices: [String: Choice] = [:]
  /// Told after the reader opens or closes a fold, which changes its row's height.
  @ObservationIgnored var changed: () -> Void = {}

  /// The choice for `key`, made the first time it is asked for.
  func choice(_ key: String) -> Choice {
    if let choice = choices[key] { return choice }
    let choice = Choice()
    choices[key] = choice
    return choice
  }

  /// The reader's choice for `key`, `nil` before they made one, without making a ``Choice``
  /// to observe: for the table's AppKit cells, which read it for every row they show.
  func madeChoice(_ key: String) -> Bool? {  // swiftlint:disable:this discouraged_optional_boolean
    choices[key]?.isExpanded
  }

  /// A thought can start inside a Worked fold and finish in a different cell.
  /// Only rows observed while streaming acquire a duration.
  func reasoningDuration(_ row: Row) -> TimeInterval? {
    switch (row.isStreaming, reasoning[row.id]) {
    case (true, .started): return nil
    case (true, _):
      choices["reasoning-\(row.id)"]?.isExpanded = nil
      reasoning[row.id] = .started(Date())
      return nil
    case (false, .started(let start)):
      let duration = Date().timeIntervalSince(start)
      reasoning[row.id] = .finished(duration)
      return duration
    case (false, .finished(let duration)): return duration
    case (false, nil): return nil
    }
  }

  /// Forgets every choice and timer when another session opens.
  func reset() {
    choices = [:]
    reasoning = [:]
  }
}

extension NativeViewContext {
  /// Where the transcript keeps its folds' choices; `nil` keeps each in its view's state.
  var transcriptDisclosures: TranscriptDisclosures? {
    get { self[TranscriptDisclosuresOption.self] }
    set { self[TranscriptDisclosuresOption.self] = newValue }
  }

  private enum TranscriptDisclosuresOption: NativeContextKey {
    static let defaultValue: TranscriptDisclosures? = nil
  }
}

/// Shares the transcript’s disclosure store, or owns one for a standalone detail.
@MainActor struct RowDisclosure {
  let store: TranscriptDisclosures
  init(_ context: NativeViewContext = .init()) {
    store = context.transcriptDisclosures ?? TranscriptDisclosures()
  }

  func isExpanded(_ key: String, default fallback: Bool = false) -> Bool {
    store.choice(key).isExpanded ?? fallback
  }

  func choose(_ expanded: Bool, for key: String) {
    store.choice(key).isExpanded = expanded
    store.changed()
  }

  func forget(_ key: String) {
    store.choice(key).isExpanded = nil
    store.changed()
  }

  /// A binding to the fold `key`'s open state, closed until the reader opens it.
  func binding(_ key: String) -> NativeValue<Bool> {
    NativeValue(get: { isExpanded(key) }, set: { choose($0, for: key) })
  }
}
