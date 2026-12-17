import Foundation
import Observation
import OmnigentPlatform
import OmnigentUIComponents

/// A chat with tabs remembers its Chat/Terminal choice in the window.
@Observable
final class ConversationModeRoute {
  private var stored: SessionViewMode = .chat
  /// The window's memory of the choice; `nil` without tabs.
  @ObservationIgnored var remembered: SessionViewChoice?

  /// The mode the screen shows.
  var mode: SessionViewMode {
    get { remembered.map { $0.mode ?? .chat } ?? stored }
    set {
      if let remembered {
        if remembered.mode != newValue { remembered.mode = newValue }
      } else if stored != newValue {
        stored = newValue
      }
    }
  }

  /// The screen's binding.
  /// - Parameters:
  ///   - remembered: The window's memory of the choice; `nil` without tabs.
  ///   - source: This object’s binding, whose `mode` projection compares equal.
  /// - Returns: The binding.
  func mode(
    _ remembered: SessionViewChoice?, _ source: NativeValue<ConversationModeRoute>
  ) -> NativeValue<SessionViewMode> {
    self.remembered = remembered
    return source.mode
  }
}

/// Whether a conversation's right panel shows, for a key-path binding (`$route.isShown`) that
/// compares equal across updates, so the screen re-renders only when the panel changes.
@Observable
final class ConversationPanelRoute {
  /// The chat's own choice; `nil` until it shows or hides the panel.
  var choice: WorkspacePanelDefault? {
    didSet {
      if choice != oldValue { savePanel() }
    }
  }
  @ObservationIgnored private var storage: (defaults: UserDefaults, key: String)?
  @ObservationIgnored var preferredWidth: CGFloat? {
    didSet {
      if preferredWidth != oldValue { savePanel() }
    }
  }

  /// A visited session keeps its panel even if another chat changes the new-chat default.
  func remember(
    sessionID: String, account: TabRestorationBinding.Scope, defaults: UserDefaults
  ) {
    guard storage == nil else { return }
    let scope = TabPersistence.key(account.server, viewerID: account.viewerID)
    let key = "omnigent:workspace-panel:\(scope):\(sessionID)"
    let saved = defaults.dictionary(forKey: key)
    if let width = saved?["width"] as? Double, width.isFinite, width > 0 {
      preferredWidth = width
    }
    if choice == nil, let shown = saved?["shown"] as? Bool {
      choice = shown ? .open : .collapsed
    }
    storage = (defaults, key)
    if (saved?["shown"] as? Bool) != isShown { savePanel() }
  }

  private func savePanel() {
    guard let storage else { return }
    var record: [String: Any] = ["shown": isShown]
    if let preferredWidth { record["width"] = Double(preferredWidth) }
    storage.defaults.set(record, forKey: storage.key)
  }

  /// Whether the panel shows before the chat chooses.
  private(set) var showsByDefault = false

  /// Whether the panel shows; showing or hiding it records the chat's choice. A write that
  /// changes nothing (a panel presentation syncing its binding) records none.
  var isShown: Bool {
    get { choice.map { $0 == .open } ?? showsByDefault }
    set {
      guard newValue != isShown else { return }
      choice = newValue ? .open : .collapsed
    }
  }

  /// The screen's binding, after updating what shows before the chat chooses (only a change is
  /// written, so the first render already has the right default).
  /// - Parameters:
  ///   - preference: The stored default (Settings).
  ///   - isSheet: The panel is a sheet (compact width), where it starts closed.
  ///   - source: This object’s binding, whose `isShown` projection compares equal.
  /// - Returns: The binding.
  func isShown(
    default preference: WorkspacePanelDefault, isSheet: Bool,
    _ source: NativeValue<ConversationPanelRoute>
  ) -> NativeValue<Bool> {
    startsShown(preference.showsPanel(isSheet: isSheet))
    return source.isShown
  }

  /// Sets whether the panel shows before the chat chooses; only a change is written.
  /// - Parameter shows: Whether it shows.
  func startsShown(_ shows: Bool) {
    if storage == nil, showsByDefault != shows { showsByDefault = shows }
  }
}
