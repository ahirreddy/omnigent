public import AppKit
import Observation
public import OmnigentPlatform
import UniformTypeIdentifiers

/// Local Server preferences for apps that build their own Settings window.
public struct LocalServerSettingsView {
  private let desktop: DesktopController

  /// Creates the view with this desktop's services.
  public init(desktop: DesktopController) {
    self.desktop = desktop
  }

  /// Builds the scrolling, native settings form.
  public func makeView(in context: NativeViewContext = .init()) -> NSView {
    LocalServerSettingsTab(
      manager: desktop.localServer, preferences: desktop.localServerPreferences,
      showLogs: desktop.showServerLogs
    ).makeView(in: context)
  }
}

@Observable final class LocalServerSettingsTab {
  let manager: LocalServerManager
  let preferences: LocalServerPreferences
  let showLogs: () -> Void
  private var message: String?

  init(
    manager: LocalServerManager, preferences: LocalServerPreferences,
    showLogs: @escaping () -> Void
  ) {
    self.manager = manager
    self.preferences = preferences
    self.showLogs = showLogs
  }

  func makeView(in context: NativeViewContext = .init()) -> MacGeneralSettingsForm {
    if manager.capability.isAvailable, manager.cli == .notChecked {
      Task { [manager] in await manager.refreshCLI() }
    }
    return MacGeneralSettingsForm(in: context) { [self] context in
      if case .unavailable(let reason) = manager.capability {
        return [
          DesktopSettingsSection(rows: [LocalServerNotice.content(reason.explanation, locked: true)]
          ),
          menuBarSection,
        ]
      }
      return [
        statusSection(context.locale), cliSection(context.locale), startupSection(context.locale),
        menuBarSection, logsSection,
      ]
    }
  }

  private var fields: NativeValue<LocalServerPreferences> { .constant(preferences) }

  private func statusSection(_ locale: Locale) -> DesktopSettingsSection {
    var rows: [NativeSettingsContent] = []
    rows.append(
      LocalServiceSettings(
        title: "Server", tone: manager.server.tone, summary: manager.server.summary,
        startTitle: "Start", canStart: manager.server.canStart, canStop: manager.server.canStop,
        start: { [manager] in LocalServerActions.startServer(manager) },
        stop: { [manager] in LocalServerActions.stopServer(manager) }
      ).content)
    if let ownership = manager.server.ownership {
      rows.append(
        SettingsValueRow.content(
          String(localized: "Started by", locale: locale), value: ownership.label))
    }
    if let version = manager.server.endpoint?.manifest?.serverVersion {
      rows.append(
        SettingsValueRow.content(
          String(localized: "Server version", locale: locale), value: version))
    }
    rows.append(
      LocalServiceSettings(
        title: "Host", tone: manager.host.tone, summary: manager.host.summary,
        startTitle: "Start…", canStart: manager.host.canStart, canStop: manager.host.canStop,
        start: { [manager] in LocalServerActions.startHost(manager, fallback: nil) },
        stop: { [manager] in LocalServerActions.stopHost(manager) }
      ).content)
    return DesktopSettingsSection(
      "This Mac",
      footer:
        "Hosting lets a server run agents on this Mac. This Mac's own server hosts without asking; any other server asks first.",
      rows: rows)
  }

  private func cliSection(_ locale: Locale) -> DesktopSettingsSection {
    var rows: [NativeSettingsContent] = []
    rows.append(
      SettingsValueRow.content(
        String(localized: "Command", locale: locale), value: cliDescription,
        error: manager.cli.resolution == nil, selectable: true))
    if case .missing(let error) = manager.cli {
      rows.append(LocalServerNotice.content(error.message))
    }
    rows.append(
      LocalSettingsActions.content([
        .init("Choose…", help: "Choose command-line tool", perform: chooseCLI),
        .init("Use Automatic", enabled: preferences.cliPath != nil) { [self] in
          preferences.cliPath = nil
          Task { await manager.refreshCLI() }
        },
        .init("Refresh", trailing: true) { [manager] in Task { await manager.refreshCLI() } },
      ]))
    return DesktopSettingsSection(
      "Command-Line Tool",
      footer:
        "Automatic looks on your login shell's PATH, then in ~/.local/bin (uv tool, pipx), Homebrew and ~/.cargo/bin.",
      rows: rows)
  }

  private var cliDescription: String {
    switch manager.cli {
    case .notChecked, .checking: "Looking\u{2026}"
    case .found(let resolution): resolution.command.displayString
    case .missing: "Not found"
    }
  }

  private func startupSection(_ locale: Locale) -> DesktopSettingsSection {
    var rows: [NativeSettingsContent] = []
    rows.append(
      LocalPreferenceRow.toggle("Start the server when Omnigent opens", fields.startOnLaunch))
    rows.append(
      LocalPreferenceRow.toggle(
        "Restart the server or host after a crash", fields.restartOnCrash))
    rows.append(LocalPreferenceRow.toggle("Choose port automatically", automaticPort))
    if preferences.port != nil {
      rows.append(LocalPreferenceRow.port(preferences))
    }
    rows.append(
      SettingsValueRow.content(
        String(localized: "Data directory", locale: locale), value: manager.dataDirectory.path,
        selectable: true, lineBreakMode: .byTruncatingMiddle))
    rows.append(
      LocalSettingsActions.content([
        .init("Choose…", help: "Choose data directory", perform: chooseDataDirectory),
        .init("Use Default", enabled: preferences.dataDirectory != nil) { [preferences] in
          preferences.dataDirectory = nil
        },
      ]))
    return DesktopSettingsSection(
      "Server",
      footer:
        "An automatic port uses 6767 when it is free and is shared with `omnigent run` in Terminal. A fixed port runs a separate server. Changes apply the next time the server starts.",
      rows: rows)
  }

  private var menuBarSection: DesktopSettingsSection {
    let rows = [
      LocalPreferenceRow.toggle(
        "Show Omnigent in the menu bar", fields.showsMenuBarExtra,
        anchor: "settings.local-server.menu-bar")
    ]
    return DesktopSettingsSection("Menu Bar", rows: rows)
  }

  private var logsSection: DesktopSettingsSection {
    var rows: [NativeSettingsContent] = []
    rows.append(
      LocalSettingsActions.content([
        .init("Show Server Logs") { [showLogs] in showLogs() },
        .init("Open Log Folder") { [self] in message = LocalServerActions.revealLogFolder(manager)
        },
      ]))
    if let message { rows.append(LocalServerNotice.content(message)) }
    return DesktopSettingsSection("Logs", rows: rows)
  }

  private var automaticPort: NativeValue<Bool> {
    NativeValue(
      get: { [preferences] in preferences.port == nil },
      set: { [preferences] in preferences.port = $0 ? nil : 6767 })
  }

  private func chooseCLI() {
    let panel = NSOpenPanel()
    panel.message = "Choose the omnigent command-line tool."
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = false
    panel.treatsFilePackagesAsDirectories = true
    panel.allowedContentTypes = [.unixExecutable, .item]
    guard panel.runModal() == .OK, let url = panel.url else { return }
    preferences.cliPath = url.path
    Task { await manager.refreshCLI() }
  }

  private func chooseDataDirectory() {
    let panel = NSOpenPanel()
    panel.message = "Choose the directory for the server's database, artifacts and logs."
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.canCreateDirectories = true
    guard panel.runModal() == .OK, let url = panel.url else { return }
    preferences.dataDirectory = url.path
  }
}
