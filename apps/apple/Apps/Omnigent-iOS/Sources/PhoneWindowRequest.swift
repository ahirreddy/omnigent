import OSLog
import OmnigentAppUI
import UIKit

extension PhoneWindowRequest {
  /// Requests a distinct scene, including when the same session is open elsewhere.
  @MainActor func activate() {
    let activation = UISceneSessionActivationRequest(userActivity: activity())
    UIApplication.shared.activateSceneSession(for: activation) { error in
      Logger(subsystem: "ai.omnigent.ios", category: "window").error(
        "Opening a window failed: \(error.localizedDescription, privacy: .private)")
    }
  }
}
