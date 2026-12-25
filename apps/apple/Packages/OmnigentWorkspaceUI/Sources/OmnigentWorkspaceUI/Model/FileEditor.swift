import Foundation
public import Observation
public import OmnigentCoreFFI

/// Manages edits, autosave, and conflict resolution for a single workspace text file.
@Observable
public final class FileEditor {
  /// Save status displayed in the editor toolbar.
  nonisolated public enum Status: Hashable, Sendable {
    /// No unsaved edits.
    case clean
    /// Local edits awaiting save.
    case unsaved
    /// Save request in flight.
    case saving
    /// Recently saved confirmation state.
    case saved
    /// Save failed with error message.
    case failed(String)
  }

  /// External modification detected while local edits were unsaved.
  nonisolated public struct Conflict: Hashable, Sendable {
    /// Latest server text, or `nil` when deleted or non-text.
    public var latest: String?
  }

  /// Workspace-relative file path.
  public let path: String
  let initialByteCount: Int
  /// Current editable text normalized to LF.
  public var text: String {
    get {
      if let typed = typedText {
        typedText = nil
        storedText = typed()
      }
      return storedText
    }
    set {
      typedText = nil
      guard newValue != storedText else { return }
      storedText = newValue
      edited(dirty: newValue != base)
    }
  }
  /// Incremented when `text` changes externally so bound text views reload.
  public private(set) var textRevision = 0
  /// Last saved LF-normalized text.
  public private(set) var base: String
  /// Whether unsaved local edits exist.
  public private(set) var isDirty = false
  /// Current editor save status.
  public private(set) var status = Status.clean
  /// Active server conflict, if any.
  public private(set) var conflict: Conflict?
  /// Autosave debounce delay, or `nil` for manual save only.
  @ObservationIgnored public var autosaveDelay: Duration? = .milliseconds(1_500)
  @ObservationIgnored var savedNoticeDuration: Duration = .seconds(2)

  @ObservationIgnored private var storedText: String
  @ObservationIgnored private var typedText: (() -> String)?
  private let crlf: Bool
  private let write: (String, String?) async throws(WorkspaceFailure) -> FileSaveResult
  @ObservationIgnored private var serverText: String
  @ObservationIgnored private var conflictServerText: String?
  @ObservationIgnored private var pendingSave: Task<Void, Never>?
  @ObservationIgnored private var clearSaved: Task<Void, Never>?
  @ObservationIgnored private var isSaving = false

  /// Creates an editor initialized from server `text` and `lineEnding`.
  public init(
    path: String, text: String, lineEnding: LineEnding,
    write: @escaping (String, String?) async throws(WorkspaceFailure) -> FileSaveResult
  ) {
    self.path = path
    initialByteCount = text.utf8.count
    crlf = lineEnding == .crlf
    serverText = text
    let editable = crlf ? text.replacingOccurrences(of: "\r\n", with: "\n") : text
    storedText = editable
    base = editable
    self.write = write
  }

  /// Whether the underlying file uses CRLF line endings.
  public var usesCRLF: Bool { crlf }

  /// Marks the editor dirty and schedules autosave without eagerly copying text.
  public func textEdited(_ current: @escaping () -> String) {
    typedText = current
    edited(dirty: true)
  }

  /// Persists edits to the server, optionally overwriting conflicts when `force` is true.
  public func save(force: Bool = false) async {
    pendingSave?.cancel()
    pendingSave = nil
    guard !isSaving, isDirty || force, conflict == nil || force else { return }
    let content = text
    guard content != base || force else {
      updateDirty()
      setStatus(.clean)
      return
    }
    isSaving = true
    setStatus(.saving)
    let raw = crlf ? content.replacingOccurrences(of: "\n", with: "\r\n") : content
    do {
      switch try await write(raw, force ? nil : serverText) {
      case .saved:
        serverText = raw
        base = content
        conflict = nil
        updateDirty()
        setStatus(isDirty ? .unsaved : .saved)
      case .conflict(let latest):
        raiseConflict(latest)
        setStatus(.unsaved)
      }
    } catch {
      setStatus(.failed(error.message))
    }
    isSaving = false
    if status == .saved {
      showSavedBriefly()
    } else if status == .unsaved, conflict == nil {
      scheduleSave()
    }
  }

  /// Adopts the latest server text and clears any conflict.
  public func loadLatest() {
    pendingSave?.cancel()
    if let raw = conflictServerText {
      serverText = raw
      base = editable(raw)
    }
    conflict = nil
    conflictServerText = nil
    replaceText(base)
    setStatus(.clean)
  }

  /// Reverts local edits to the last saved text, or loads latest on conflict.
  public func revert() {
    guard conflict == nil else {
      loadLatest()
      return
    }
    pendingSave?.cancel()
    replaceText(base)
    setStatus(.clean)
  }

  /// Reconciles refreshed server text against local state.
  public func serverChanged(_ raw: String) {
    guard raw != serverText else { return }
    if isDirty {
      pendingSave?.cancel()
      raiseConflict(raw)
    } else {
      serverText = raw
      base = editable(raw)
      replaceText(base)
    }
  }

  private func replaceText(_ new: String) {
    text = new
    textRevision += 1
    updateDirty()
  }

  private func raiseConflict(_ raw: String?) {
    conflictServerText = raw
    conflict = Conflict(latest: raw.map(editable))
  }

  private func editable(_ raw: String) -> String {
    crlf ? raw.replacingOccurrences(of: "\r\n", with: "\n") : raw
  }

  private func updateDirty() {
    let dirty = text != base
    if dirty != isDirty { isDirty = dirty }
  }

  private func setStatus(_ new: Status) { if new != status { status = new } }

  private func edited(dirty: Bool) {
    if dirty != isDirty { isDirty = dirty }
    guard !isSaving else { return }
    setStatus(isDirty ? .unsaved : .clean)
    if isDirty, conflict == nil { scheduleSave() }
  }

  private func scheduleSave() {
    pendingSave?.cancel()
    guard let autosaveDelay else { return }
    pendingSave = Task { [weak self] in
      do { try await Task.sleep(for: autosaveDelay) } catch { return }
      await self?.save()
    }
  }

  private func showSavedBriefly() {
    clearSaved?.cancel()
    clearSaved = Task { [weak self, savedNoticeDuration] in
      do { try await Task.sleep(for: savedNoticeDuration) } catch { return }
      if let self, status == .saved { status = .clean }
    }
  }
}

/// Tracks unsaved file edits across live workspace browsers for app-quit prompts.
public enum UnsavedFileEdits {
  private final class WeakModel {
    weak var model: WorkspaceBrowserModel?
    init(_ model: WorkspaceBrowserModel) { self.model = model }
  }

  private static var models: [WeakModel] = []
  private static var live: [WorkspaceBrowserModel] { models.compactMap(\.model) }

  static func register(_ model: WorkspaceBrowserModel) {
    models.removeAll { $0.model == nil }
    models.append(WeakModel(model))
  }

  /// Paths with unsaved edits across all live workspace browsers.
  public static var paths: [String] { live.flatMap(\.unsavedPaths) }

  /// Saves all unsaved edits and returns any paths still unsaved.
  public static func saveAll() async -> [String] {
    var unsaved: [String] = []
    for model in live { unsaved += await model.saveAll() }
    return unsaved
  }

  /// Discards all unsaved edits across live browsers.
  public static func discardAll() { for model in live { model.discardAll() } }

  /// Prompt title summarizing `paths`.
  public static func title(for paths: [String]) -> String {
    if paths.count == 1, let path = paths.first {
      return "Save changes to \u{201C}\(WorkspacePaths.name(of: path))\u{201D}?"
    }
    return "Save changes to \(paths.count) files?"
  }

  /// Standard unsaved-changes confirmation message.
  public static let message = "Your changes will be lost if you don't save them."
}
