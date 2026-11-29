import SwiftUI

/// QuickPick actions supplied by the focused conversation and its terminal.
@MainActor
struct FocusedPaletteCommand {
  let id: String
  let title: String
  let symbol: String
  let shortcut: KeyboardShortcut?
  let action: KeyPath<SessionCommandActions, (@MainActor () -> Void)?>

  private init(
    _ id: String, _ title: String, _ symbol: String, _ shortcut: KeyboardShortcut?,
    _ action: KeyPath<SessionCommandActions, (@MainActor () -> Void)?>
  ) {
    self.id = id
    self.title = title
    self.symbol = symbol
    self.shortcut = shortcut
    self.action = action
  }

  private static let commands: [Self] = [
    Self("rename", "Rename session…", "pencil", AppShortcuts.renameSession, \.rename),
    Self(
      "toggleUnread", "Mark session read or unread", "envelope.badge", AppShortcuts.toggleUnread,
      \.toggleUnread),
    Self("togglePin", "Pin or unpin session", "pin", AppShortcuts.togglePin, \.togglePin),
    Self("fork", "Fork session…", "arrow.triangle.branch", AppShortcuts.forkSession, \.fork),
    Self("archive", "Archive session", "archivebox", AppShortcuts.archiveSession, \.archive),
    Self(
      "addNestedAgent", "Add nested agent…", "person.badge.plus", AppShortcuts.addNestedAgent,
      \.addNestedAgent),
    Self("send", "Send message", "paperplane", AppShortcuts.send, \.send),
    Self("interrupt", "Stop current turn", "stop.circle", AppShortcuts.stopAgent, \.interrupt),
    Self(
      "jumpToLatest", "Jump to latest message", "arrow.down.to.line", AppShortcuts.jumpToLatest,
      \.jumpToLatest),
    Self("chooseModel", "Choose model…", "cpu", AppShortcuts.chooseModel, \.chooseModel),
    Self("cycleModel", "Next model", "cpu", AppShortcuts.cycleModel, \.cycleModel),
    Self(
      "cycleEffort", "Next reasoning effort", "gauge.with.dots.needle.50percent",
      AppShortcuts.cycleEffort, \.cycleEffort),
    Self(
      "previousSession", "Previous session", "chevron.up", AppShortcuts.previousSession,
      \.previousSession),
    Self("nextSession", "Next session", "chevron.down", AppShortcuts.nextSession, \.nextSession),
    Self(
      "splitTerminalRight", "Split terminal right", "rectangle.split.2x1",
      AppShortcuts.splitTerminalRight, \.splitTerminalRight),
    Self(
      "splitTerminalDown", "Split terminal down", "rectangle.split.1x2",
      AppShortcuts.splitTerminalDown, \.splitTerminalDown),
    Self(
      "previousTerminalPane", "Previous terminal pane", "arrow.left.square",
      AppShortcuts.previousPane, \.previousTerminalPane),
    Self(
      "nextTerminalPane", "Next terminal pane", "arrow.right.square", AppShortcuts.nextPane,
      \.nextTerminalPane),
    Self("closeTerminalPane", "Close terminal pane…", "xmark.rectangle", nil, \.closeTerminalPane),
  ]

  static func entries(for actions: SessionCommandActions) -> [PaletteEntry] {
    commands.compactMap { command in
      guard actions[keyPath: command.action] != nil else { return nil }
      return PaletteEntry(
        id: "focused-\(command.id)", title: command.title, detail: "Current session",
        symbol: command.symbol, shortcut: command.shortcut.map(AppShortcuts.text) ?? "",
        target: .focusedCommand(command.id))
    }
  }

  static func perform(_ id: String, in actions: SessionCommandActions) {
    guard let command = commands.first(where: { $0.id == id }) else { return }
    actions[keyPath: command.action]?()
  }
}
