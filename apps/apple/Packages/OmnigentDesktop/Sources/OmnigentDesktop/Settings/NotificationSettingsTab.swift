import AppKit
import Observation
import OmnigentPlatform

@Observable final class NotificationSettingsTab {
  let preferences: DesktopPreferences
  let notifications: DesktopNotificationCenter
  let isAvailable: Bool
  var listSounds: @MainActor () throws -> [String] = SystemSounds.names
  private var soundNames: [String] = []
  private var errorMessage: String?
  private let sounds = NativeObservation()

  init(
    preferences: DesktopPreferences, notifications: DesktopNotificationCenter,
    isAvailable: Bool = DesktopNotificationCenter.isAvailable
  ) {
    self.preferences = preferences
    self.notifications = notifications
    self.isAvailable = isAvailable
  }

  func makeView(in context: NativeViewContext = .init()) -> NotificationSettingsForm.Form {
    let form = NotificationSettingsForm.Form()
    form.owner = self
    var current = preferences.soundName
    sounds.bind { [preferences] in
      preferences.soundName
    } update: { [weak self] name in
      guard current != name else { return }
      current = name
      self?.preview()
    }
    loadSounds()
    form.update(in: context)
    Task { [weak self] in await self?.refreshAuthorization() }
    return form
  }

  var model: NotificationSettingsForm {
    let fields = NativeValue<DesktopPreferences>.constant(preferences)
    return NotificationSettingsForm(
      permission: permissionLabel, permissionAction: permissionAction,
      turnEnded: fields.notifyTurnEnded, asksForInput: fields.notifyElicitations,
      runnerOffline: fields.notifyRunnerOffline, playSound: fields.soundEnabled,
      sound: fields.soundName, choices: soundNames, error: errorMessage)
  }

  private var permissionAction: NotificationSettingsForm.PermissionAction? {
    switch notifications.authorization {
    case .notDetermined, .unknown:
      .init(title: "Allow Notifications\u{2026}", enabled: isAvailable) {
        Task { await self.requestAuthorization() }
      }
    case .denied, .provisional:
      .init(
        title: "Open Notification Settings\u{2026}", enabled: true,
        perform: openSystemNotificationSettings)
    case .authorized:
      nil
    }
  }

  private var permissionLabel: String {
    guard isAvailable else { return "Unavailable outside the app" }
    return switch notifications.authorization {
    case .unknown: "Checking\u{2026}"
    case .notDetermined: "Not requested"
    case .denied: "Off in System Settings"
    case .authorized: "Allowed"
    case .provisional: "Delivered quietly"
    }
  }

  private func loadSounds() {
    do {
      soundNames = try listSounds()
      if !soundNames.contains(preferences.soundName), let first = soundNames.first {
        preferences.soundName =
          soundNames.contains(SystemSounds.defaultName) ? SystemSounds.defaultName : first
      }
    } catch {
      soundNames = []
      errorMessage = "Could not list system sounds: \(error.localizedDescription)"
    }
  }

  private func preview() {
    do {
      try SystemSounds.play(preferences.soundName)
    } catch {
      errorMessage = "Could not play \(preferences.soundName)."
    }
  }

  private func refreshAuthorization() async {
    guard isAvailable else { return }
    do {
      try await notifications.refreshAuthorization()
    } catch {
      errorMessage = "Could not read notification permission: \(error)"
    }
  }

  private func requestAuthorization() async {
    do {
      try await notifications.requestAuthorization()
    } catch {
      errorMessage = "Could not request notification permission: \(error)"
    }
  }

  private func openSystemNotificationSettings() {
    let url = DesktopNotificationCenter.systemSettingsURL(
      bundleIdentifier: Bundle.main.bundleIdentifier)
    guard let url, NSWorkspace.shared.open(url) else {
      errorMessage = "Open System Settings > Notifications to change this."
      return
    }
  }
}
