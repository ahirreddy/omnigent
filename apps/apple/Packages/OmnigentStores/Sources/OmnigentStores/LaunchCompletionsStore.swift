public import Foundation
public import Observation
public import OmnigentCoreFFI

/// The new-session composer's `/` skills and `@` mentions before a session exists.
@Observable
public final class LaunchCompletionsStore {
  /// Where skills and files are read from.
  public struct Target: Hashable, Sendable {
    /// The host.
    public var hostID: String
    /// The harness the session will run, which decides the skills and the `$` prefix.
    public var harness: String?
    /// The agent, for its bundled skills.
    public var agentID: String?
    /// The absolute folder the session works in.
    public var folder: String

    /// Creates a target.
    public init(hostID: String, harness: String?, agentID: String?, folder: String) {
      self.hostID = hostID
      self.harness = harness
      self.agentID = agentID
      self.folder = folder
    }
  }

  /// Skills for the `/` menu.
  public private(set) var skills: [SlashCommand] = []
  /// Why the `/` menu has no or partial skills; `nil` when complete.
  public private(set) var skillsNote: String?
  /// Folder paths for the `@` menu, relative to the target's folder; folders end in `/`.
  public internal(set) var mentionCandidates: [String] = []
  /// Paths tagged with `@`, shown as chips.
  public internal(set) var mentions: [String] = []
  @ObservationIgnored let mentionHistory = DraftMentionHistory()
  /// Why the `@` menu has no results.
  public internal(set) var mentionProblem: String?

  private let core: ClientCore
  @ObservationIgnored private var skillsTarget: Target?
  @ObservationIgnored var mentionQuery: String?
  @ObservationIgnored var mentionTask: Task<Void, Never>?
  @ObservationIgnored private var offersWorkflows = false
  @ObservationIgnored private var readWorkflows = false

  init(core: ClientCore) { self.core = core }

  /// Reads the skills for `target`, or says why there are none (`unavailable`, in the web's words).
  public func loadSkills(_ target: Target?, unavailable: String?) async {
    guard let target, unavailable == nil else {
      skillsTarget = nil
      if !skills.isEmpty { skills = [] }
      if skillsNote != unavailable { skillsNote = unavailable }
      return
    }
    guard target != skillsTarget else { return }
    skillsTarget = target
    do {
      let catalog = try await core.hostSkills(
        hostId: target.hostID, harness: target.harness ?? "", path: target.folder,
        agentId: target.agentID)
      if !readWorkflows {
        readWorkflows = true
        offersWorkflows = (try? await core.slashOptions())?.workflows ?? false
      }
      guard skillsTarget == target else { return }
      let shown = catalog.skills.filter {
        offersWorkflows || !OmnigentCoreFFI.isWorkflowSkill(name: $0.name)
      }
      skills = OmnigentCoreFFI.skillCommands(harness: target.harness, skills: shown)
      skillsNote =
        catalog.warnings.isEmpty
        ? nil : "Some skills could not be read: \(catalog.warnings.joined(separator: "; "))"
    } catch {
      guard skillsTarget == target else { return }
      skillsTarget = nil
      skills = []
      skillsNote = "Skills are unavailable: \(coreError(error).message)"
    }
  }

  /// Lists the target's folder for the `@` mention being typed at the end of `draft`.
  public func draftChanged(_ draft: String, target: Target?) {
    let query = target == nil ? nil : ComposerStore.mentionQuery(in: draft)
    updateMentionSearch(query: query, errorPrefix: "Could not list the folder") { query in
      guard let target else { return [] }
      return try await self.listMentions(query, target: target)
    }
  }

  private func listMentions(_ query: String, target: Target) async throws -> [String] {
    let root = target.folder.hasSuffix("/") ? String(target.folder.dropLast()) : target.folder
    let folder = query.lastIndex(of: "/").map { String(query[..<$0]) } ?? ""
    let entries = try await core.hostEntries(
      hostId: target.hostID, path: folder.isEmpty ? root : "\(root)/\(folder)")
    let listing = entries.map {
      MentionEntry(
        path: Self.relative($0.path, to: root), name: $0.name, isDirectory: $0.isDirectory)
    }
    return ComposerStore.mentionRows(query: query, listing: listing)
  }

  static func relative(_ path: String, to root: String) -> String {
    let prefix = root == "/" ? "/" : root + "/"
    return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
  }

  /// Tags `path` (a file, or a folder ending in `/`) to go with the first message.
  public func addMention(_ path: String) { addUniqueMention(path) }

  /// Untags `path`.
  public func removeMention(_ path: String, undoManager: UndoManager? = nil) {
    mentionHistory.remove(path, from: self, using: undoManager)
  }

  /// Clears the tags after the session started.
  public func clearMentions() {
    mentionHistory.reset()
    if !mentions.isEmpty { mentions = [] }
  }

  /// `text` with the tagged paths' marker lines ahead of it, worded for `harness`.
  public func message(_ text: String, harness: String?) -> String {
    guard !mentions.isEmpty else { return text }
    return OmnigentCoreFFI.mentionPreamble(harness: harness, paths: mentions) + text
  }
}

extension ConnectionStore {
  /// The new-session composer's skills and mentions; `nil` without a core.
  public func launchCompletions() -> LaunchCompletionsStore? {
    core.map { LaunchCompletionsStore(core: $0) }
  }
}
