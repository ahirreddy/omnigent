import Foundation
import OmnigentUIComponents

/// A bounded visit history shared by the windows connected to one server account.
@MainActor
enum RecentSessionVisits {
  static func read(account: String?, defaults: UserDefaults = .standard) -> [String] {
    guard let account else { return [] }
    return defaults.stringArray(forKey: "sessionVisits." + account) ?? []
  }

  static func record(_ id: String?, account: String?, defaults: UserDefaults = .standard) {
    guard let id, let account else { return }
    let previous = read(account: account, defaults: defaults)
    guard previous.first != id else { return }
    let updated =
      [id] + previous.filter { $0 != id }.prefix(RecentSessionsSwitcherState.historyLimit - 1)
    defaults.set(Array(updated), forKey: "sessionVisits." + account)
  }
}
