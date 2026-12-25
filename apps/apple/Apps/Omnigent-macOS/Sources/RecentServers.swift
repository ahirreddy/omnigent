import Foundation
import Observation
import OmnigentAppUI
import OmnigentDesktop

@Observable
final class RecentServers {
  static let defaultsKey = "omnigent.recentServers"
  private static let leftAtChooserKey = "omnigent.leftAtServerChooser"
  static let limit = 10
  private(set) var urls: [URL]
  private(set) var rejectedEntries: [String] = []
  @ObservationIgnored private let defaults: UserDefaults

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    var valid: [URL] = []
    var rejected: [String] = []
    for entry in defaults.stringArray(forKey: Self.defaultsKey) ?? [] {
      if let url = URL(string: entry), url.scheme != nil {
        valid.append(url)
      } else {
        rejected.append(entry)
      }
    }
    (urls, rejectedEntries) = (valid, rejected)
  }
  func record(_ url: URL) {
    urls = Array(([url] + urls.filter { $0 != url }).prefix(Self.limit))
    save()
  }
  func forget(_ url: URL) {
    urls.removeAll { $0 == url }
    save()
  }
  func rememberLastWindow(in registry: ServerWindowRegistry) {
    let last =
      registry.entries.first { $0.id.instance == registry.keyWindow } ?? registry.entries.last
    defaults.set(last?.id.serverURL == nil, forKey: Self.leftAtChooserKey)
  }
  func savedWorkspace(in tabs: TabPersistence?) -> ServerWindowID? {
    guard !defaults.bool(forKey: Self.leftAtChooserKey), let server = urls.first,
      server.query == nil, server.fragment == nil,
      let instance = tabs?.savedWorkspace(for: server, defaults: defaults)
    else { return nil }
    let id = ServerWindowID(instance: instance, serverURL: server)
    return (try? id.origin) == nil ? nil : id
  }
  private func save() { defaults.set(urls.map(\.absoluteString), forKey: Self.defaultsKey) }
}
