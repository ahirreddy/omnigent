import Foundation
import Observation

/// Each account's collapsed family keys, including the section or folder they were closed in.
@MainActor
@Observable
final class SidebarFamilyDisclosures {
  static let shared = SidebarFamilyDisclosures()
  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private var loaded: [String: Set<String>] = [:]
  private var revision = 0

  init(defaults: UserDefaults = .standard) { self.defaults = defaults }

  subscript(account: String?) -> Set<String> {
    get {
      _ = revision
      guard let account else { return [] }
      if let saved = loaded[account] { return saved }
      let saved = Set(defaults.stringArray(forKey: key(account)) ?? [])
      loaded[account] = saved
      return saved
    }
    set {
      guard let account, self[account] != newValue else { return }
      loaded[account] = newValue
      defaults.set(newValue.sorted(), forKey: key(account))
      revision += 1
    }
  }

  private func key(_ account: String) -> String { "omnigent:sidebar-collapsed-families:\(account)" }
}
