public import Observation
public import OmnigentCoreFFI

/// What a new sandbox can launch with on one server: each provider's profiles, the caller's
/// GitHub repositories and their branches, and a sandbox fork's starting repositories. Reads
/// only; a newer request for the same thing supersedes an older one's result.
@Observable
public final class SandboxStore {
  /// Profiles by provider.
  public private(set) var profiles: [String: CreationLoad<SandboxProfilePage>] = [:]
  /// The caller's GitHub repositories.
  public private(set) var githubRepos: CreationLoad<GithubRepoList> = .idle
  /// Branches by `owner/name`.
  public private(set) var branches: [String: CreationLoad<[String]>] = [:]
  /// A fork's starting repositories and profile, by source session.
  public private(set) var forkDefaults: [String: CreationLoad<ForkSandboxDefaults>] = [:]
  /// Profiles looked up by id, by ``profileKey(provider:id:)``: the current revision, or `nil`
  /// inside `.loaded` when the provider no longer offers it.
  public private(set) var profileChecks: [String: CreationLoad<SandboxProfile?>] = [:]

  private let core: ClientCore

  init(core: ClientCore) {
    self.core = core
  }

  /// Loads `provider`'s profiles once (again after a failure).
  public func loadProfiles(_ provider: String) async {
    await loadEntry(on: self, \.profiles, for: provider, options: .once) {
      try await core.sandboxProfiles(provider: provider, search: "", profileId: nil)
    }
  }

  /// The key of a profile looked up by id.
  public static func profileKey(provider: String, id: String) -> String { "\(provider)\n\(id)" }

  /// Looks `id` up by id, for its current revision: once, again after a failure or when
  /// `force`d, as after a launch the server refused.
  public func checkProfile(_ provider: String, id: String, force: Bool = false) async {
    let key = Self.profileKey(provider: provider, id: id)
    let options: LoadOptions = force ? .skipIfLoading : .once
    await loadEntry(on: self, \.profileChecks, for: key, options: options) {
      let page = try await core.sandboxProfiles(provider: provider, search: "", profileId: id)
      return page.profiles.first { $0.id == id }
    }
  }

  /// Reads `provider`'s profiles again, and each one looked up, after the server refused a
  /// launch: a profile may have changed or gone since it was chosen.
  public func reloadProfiles(_ provider: String) async {
    await loadEntry(on: self, \.profiles, for: provider) {
      try await core.sandboxProfiles(provider: provider, search: "", profileId: nil)
    }
    let prefix = Self.profileKey(provider: provider, id: "")
    for key in profileChecks.keys where key.hasPrefix(prefix) {
      await checkProfile(provider, id: String(key.dropFirst(prefix.count)), force: true)
    }
  }

  /// `provider`'s profiles matching `text`, for the picker's search field.
  public func searchProfiles(
    _ provider: String, text: String
  ) async -> Result<SandboxProfilePage, CoreError> {
    await coreResult {
      try await core.sandboxProfiles(provider: provider, search: text, profileId: nil)
    }
  }

  /// Loads the caller's GitHub repositories once (again after a failure).
  public func loadGithubRepos() async {
    await loadSlot(on: self, \.githubRepos, options: .once) { try await core.githubRepos() }
  }

  /// Loads the branches of `fullName` (`owner/name`) once.
  public func loadBranches(_ fullName: String) async {
    await loadEntry(on: self, \.branches, for: fullName, options: .once) {
      try await core.githubBranches(fullName: fullName)
    }
  }

  /// Loads what a fork of `sourceID` onto a new sandbox starts from.
  public func loadForkDefaults(_ sourceID: String) async {
    await loadEntry(on: self, \.forkDefaults, for: sourceID, options: .skipIfLoaded) {
      try await core.forkSandboxDefaults(sourceId: sourceID)
    }
  }
}

extension ConnectionStore {
  /// The sandbox reads for this server.
  public func sandboxes() -> SandboxStore? {
    guard let core else { return nil }
    return SandboxStore(core: core)
  }
}
