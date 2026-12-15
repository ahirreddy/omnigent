import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents
import os

/// Puts the connected server's branding in the environment: its app name, the main logo once
/// read, and whether "Powered by Omnigent" shows.
@MainActor @Observable
final class ServerBrandingEnvironment {
  let connection: ConnectionStore
  private var logo: Data?
  @ObservationIgnored private var requestedPath: String?
  @ObservationIgnored private var load: Task<Void, Never>?

  init(connection: ConnectionStore) { self.connection = connection }

  isolated deinit { load?.cancel() }

  func update(_ context: inout NativeViewContext) {
    let branding = connection.pages?.offered?.branding
    let path = branding?.logoMain
    if requestedPath != path || (path != nil && load == nil && connection.core != nil) {
      requestedPath = path
      load?.cancel()
      logo = nil
      load = nil
      if let path, let core = connection.core {
        load = Task { [weak self] in
          do {
            let image = Data(try await core.brandingLogo(path: path))
            guard !Task.isCancelled else { return }
            self?.logo = image
          } catch {
            guard !Task.isCancelled else { return }
            Logger(subsystem: "ai.omnigent.app", category: "branding").error(
              "Could not read the server's logo: \(error.localizedDescription, privacy: .public)")
          }
        }
      }
    }
    context.appBranding = Self.appBranding(branding, logo: logo)
  }

  /// The environment's branding: `nil` (the built-in look) when the server sets none.
  static func appBranding(_ branding: ServerBranding?, logo: Data?) -> AppBranding? {
    guard let branding else { return nil }
    return AppBranding(appName: branding.appName, logo: logo, poweredBy: branding.poweredBy)
  }
}
