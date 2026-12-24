import Foundation
public import Observation
public import OmnigentCoreFFI

/// Manages edits, autosave, and conflict resolution for a single workspace text file.
@Observable
public final class FileEditor {
  /// Where the edit stands, for the toolbar's status.
  nonisolated public enum Status: Hashable, Sendable {
    /// Nothing to save.
    case clean
    /// Edits wait to be saved.
    case unsaved
    /// A save is in flight.
    case saving
    /// Just saved.
    case saved
    /// The last save failed.
    case failed(String)
  }

  /// A change made elsewhere while this edit was unsaved.
  nonisolated public struct Conflict: Hashable, Sendable {
    /// The file's text now; `nil` when it was deleted or is no longer text.
    public var latest: String?
  }

  /// The file.
  public let path: String
  let initialByteCount: Int
  /// The text being edited.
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
  @ObservationIgnored private var storedText: String
  @ObservationIgnored private var typedText: (() -> String)?
  /// Incremented when ``text`` is replaced externally so attached text views reload.
  public private(set) var textRevision = 0
  /// The saved text this edit started from.
  public private(set) var base: String
  /// Whether there are edits not yet saved.
  public private(set) var isDirty = false
  /// Where the edit stands.
  public private(set) var status = Status.clean
  /// Set while a change made elsewhere waits to be resolved; saving waits too.
  public private(set) var conflict: Conflict?
  /// The pause after the last keystroke before saving; `nil` saves only on request.
  @ObservationIgnored public var autosaveDelay: Duration? = .milliseconds(1_500)
  @ObservationIgnored var savedNoticeDuration: Duration = .seconds(2)

  private let crlf: Bool
  private let write: (String, String?) async throws(WorkspaceFailure) -> FileSaveResult
  @ObservationIgnored private var serverText: String
  @ObservationIgnored private var conflictServerText: String?
  @ObservationIgnored private var pendingSave: Task<Void, Never>?
  @ObservationIgnored private var clearSaved: Task<Void, Never>?
  @ObservationIgnored private var isSaving = false

  /// An editor over `text` as read from the server.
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

  /// The file has CRLF line breaks, which the editor shows as `\n`.
  public var usesCRLF: Bool { crlf }

  /// Marks the editor unsaved and restarts autosave without eagerly reading text.
  public func textEdited(_ current: @escaping () -> String) {
    typedText = current
    edited(dirty: true)
  }

  /// Saves now.
  public func save(force: Bool = false) async {
    pendingSave?.cancel()
    pendingSave = nil
    guard !isSaving, isDirty || force, conflict == nil || force else { return }
    let content = text
    guard content != base || force else {
      // Typed back to the saved text.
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

  /// Resolves a conflict by taking the file's text now and discarding the edits.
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

  /// Discards the edits, keeping the last saved text; under a conflict, takes the latest.
  public func revert() {
    guard conflict == nil else {
      loadLatest()
      return
    }
    pendingSave?.cancel()
    replaceText(base)
    setStatus(.clean)
  }

  /// Reconciles refreshed file text: clean edits adopt it; unsaved edits raise a conflict.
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
    // Typing never updated the stored text, so assigning the saved text may change nothing.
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

  private func setStatus(_ new: Status) {
    if new != status { status = new }
  }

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
      do {
        try await Task.sleep(for: autosaveDelay)
      } catch {
        return  // Cancelled by a newer edit or a manual save.
      }
      await self?.save()
    }
  }

  private func showSavedBriefly() {
    clearSaved?.cancel()
    clearSaved = Task { [weak self, savedNoticeDuration] in
      do {
        try await Task.sleep(for: savedNoticeDuration)
      } catch {
        return  // Cancelled by the next save.
      }
      guard let self, self.status == .saved else { return }
      self.status = .clean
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

  static func register(_ model: WorkspaceBrowserModel) {
    models.removeAll { $0.model == nil }
    models.append(WeakModel(model))
  }

  private static var live: [WorkspaceBrowserModel] { models.compactMap(\.model) }

  /// The files with unsaved edits in any workspace, by path.
  public static var paths: [String] { live.flatMap(\.unsavedPaths) }

  /// Saves every unsaved edit.
  public static func saveAll() async -> [String] {
    var unsaved: [String] = []
    for model in live { unsaved += await model.saveAll() }
    return unsaved
  }

  /// Discards every unsaved edit.
  public static func discardAll() {
    for model in live { model.discardAll() }
  }

  /// The question for `paths`: "Save changes to “a.rs”?" for one file, else how many.
  public static func title(for paths: [String]) -> String {
    if paths.count == 1, let path = paths.first {
      return "Save changes to \u{201C}\(WorkspacePaths.name(of: path))\u{201D}?"
    }
    return "Save changes to \(paths.count) files?"
  }

  /// What the unsaved-edits question explains.
  public static let message = "Your changes will be lost if you don't save them."
}
