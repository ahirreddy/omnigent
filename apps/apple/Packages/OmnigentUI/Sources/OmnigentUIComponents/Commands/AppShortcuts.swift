import Foundation

#if os(macOS)
  public import AppKit
  /// Event flags used by AppKit for menu key equivalents.
  public typealias ShortcutModifiers = NSEvent.ModifierFlags
#else
  public import UIKit
  /// Modifier flags used by UIKit keyboard commands.
  public typealias ShortcutModifiers = UIKeyModifierFlags

  extension UIKeyModifierFlags {
    /// The Option key, named Alt on some keyboards.
    public static var option: Self { .alternate }
  }
#endif

/// Result returned by a native responder before falling back to system editing.
nonisolated public enum ShortcutResult: Sendable {
  case handled, ignored
}

nonisolated enum AdjustmentStep { case increment, decrement }

/// A physical navigation key or a printable menu key.
nonisolated public struct ShortcutKey: Hashable, Sendable,
  ExpressibleByExtendedGraphemeClusterLiteral
{
  /// The character or special key represented by this value.
  public let character: Character
  /// Creates a shortcut key from a single character.
  public init(_ character: Character) { self.character = character }
  /// Accepts a single grapheme as a shortcut key literal.
  public init(extendedGraphemeClusterLiteral value: Character) { self.init(value) }

  /// Return key.
  public static let `return`: Self = "\r"
  /// Tab key.
  public static let tab: Self = "\t"
  /// Escape key.
  public static let escape: Self = "\u{1b}"
  /// Space bar.
  public static let space: Self = " "
  /// Backward Delete key.
  public static let delete: Self = "\u{7f}"
  /// Up Arrow key.
  public static let upArrow: Self = "\u{f700}"
  /// Down Arrow key.
  public static let downArrow: Self = "\u{f701}"
  /// Left Arrow key.
  public static let leftArrow: Self = "\u{f702}"
  /// Right Arrow key.
  public static let rightArrow: Self = "\u{f703}"

  /// Input string for NSMenuItem or UIKeyCommand.
  @MainActor public var input: String {
    #if os(iOS)
      switch self {
      case .upArrow: return UIKeyCommand.inputUpArrow
      case .downArrow: return UIKeyCommand.inputDownArrow
      case .leftArrow: return UIKeyCommand.inputLeftArrow
      case .rightArrow: return UIKeyCommand.inputRightArrow
      case .escape: return UIKeyCommand.inputEscape
      case .delete: return UIKeyCommand.inputDelete
      default: break
      }
    #endif
    return String(character)
  }
}

/// Key chord shared by validation, shortcut hints, and system menus.
nonisolated public struct AppShortcut: Hashable, Sendable {
  /// The printable or navigation key that triggers the command.
  public let key: ShortcutKey
  /// Modifier keys held with the shortcut key.
  public let modifiers: ShortcutModifiers

  /// Creates a shortcut with Command as the default modifier.
  public init(_ key: ShortcutKey, modifiers: ShortcutModifiers = .command) {
    self.key = key
    self.modifiers = modifiers
  }

  /// Includes the key and the platform's modifier bit mask.
  public func hash(into hasher: inout Hasher) {
    hasher.combine(key)
    hasher.combine(modifiers.rawValue)
  }

  #if os(macOS)
    /// Assigns the key equivalent and modifiers to a menu item.
    @MainActor public func apply(to item: NSMenuItem) {
      item.keyEquivalent = key.input
      item.keyEquivalentModifierMask = modifiers
    }
  #else
    /// Builds a keyboard command delivered through the responder chain.
    @MainActor public func command(_ title: String, action: Selector) -> UIKeyCommand {
      UIKeyCommand(title: title, action: action, input: key.input, modifierFlags: modifiers)
    }
  #endif
}

/// Canonical keyboard shortcuts shared across menus, buttons, and the shortcut guide.
public enum AppShortcuts {
  /// Command palette.
  public static let commandPalette = AppShortcut("k", modifiers: .command)
  /// Session-scoped command palette.
  public static let findSession = AppShortcut("s", modifiers: [.command, .option])
  /// Keyboard shortcuts guide.
  public static let keyboardShortcuts = AppShortcut("/", modifiers: .command)
  /// Navigate back.
  public static let goBack = AppShortcut("[", modifiers: .command)
  /// Navigate forward.
  public static let goForward = AppShortcut("]", modifiers: .command)
  /// Recent-sessions switcher forward.
  public static let recentSessions = AppShortcut(.tab, modifiers: .control)
  /// Recent-sessions switcher backward.
  public static let recentSessionsBack = AppShortcut(.tab, modifiers: [.control, .shift])
  /// Previous session in the sidebar.
  public static let previousSession = AppShortcut(.upArrow, modifiers: [.command, .control])
  /// Next session in the sidebar.
  public static let nextSession = AppShortcut(.downArrow, modifiers: [.command, .control])
  /// Sidebar session at 0-based `index` (0–9, with 9 mapping to key 0).
  public static func sidebarSession(_ index: Int) -> AppShortcut {
    AppShortcut(ShortcutKey(Character("\((index + 1) % 10)")), modifiers: [.command, .control])
  }

  /// Send message.
  public static let send = AppShortcut(.return, modifiers: .command)
  /// Send now or queue while the agent works.
  public static let sendAlternative = AppShortcut(.return, modifiers: [.command, .option])
  /// Stop the running turn.
  public static let stopAgent = AppShortcut(".", modifiers: .command)
  /// Rename the session.
  public static let renameSession = AppShortcut("r", modifiers: [.command, .option])
  /// Toggle read/unread on the open session.
  public static let toggleUnread = AppShortcut("u", modifiers: [.command, .option])
  /// Pin or unpin the open session.
  public static let togglePin = AppShortcut("p", modifiers: [.command, .option])
  /// Archive the open session.
  public static let archiveSession = AppShortcut("a", modifiers: [.command, .shift])
  /// Fork the open session.
  public static let forkSession = AppShortcut("f", modifiers: [.command, .option])
  /// Add a nested agent beside the session.
  public static let addNestedAgent = AppShortcut("a", modifiers: [.command, .option])
  /// Focus the composer.
  public static let focusComposer = AppShortcut("l", modifiers: [.control, .shift])
  /// Scroll to the newest message.
  public static let jumpToLatest = AppShortcut(.downArrow, modifiers: .command)
  /// Previous user message in the transcript.
  public static let previousMessage = AppShortcut(.upArrow, modifiers: [.command, .option])
  /// Next user message in the transcript.
  public static let nextMessage = AppShortcut(.downArrow, modifiers: [.command, .option])
  /// Toggle dictation into the composer.
  public static let dictate = AppShortcut("v", modifiers: [.command, .option])
  /// Expand or collapse the composer editor.
  public static let expandEditor = AppShortcut("e", modifiers: [.command, .shift])
  /// Open the model picker.
  public static let chooseModel = AppShortcut("m", modifiers: [.control, .shift])
  /// Cycle to the next model.
  public static let cycleModel = AppShortcut("m", modifiers: [.control, .option])
  /// Cycle to the next reasoning effort.
  public static let cycleEffort = AppShortcut("e", modifiers: [.control, .option])

  /// Toggle chat and harness terminal view.
  public static let toggleViewMode = AppShortcut("\\", modifiers: [.command, .option])
  /// Split the focused terminal pane right.
  public static let splitTerminalRight = AppShortcut("|", modifiers: [.command, .option])
  /// Split the focused terminal pane down.
  public static let splitTerminalDown = AppShortcut("-", modifiers: [.command, .option])
  /// Toggle the right panel from the menu bar.
  public static let toggleInspector = AppShortcut("i", modifiers: [.command, .option])
  /// Toggle the right panel from the session header.
  public static let rightPanel = AppShortcut("]", modifiers: [.command, .option])
  /// Toggle the sessions sidebar.
  public static let toggleSidebar = AppShortcut("s", modifiers: [.command, .control])
  /// Toggle the sessions sidebar (web key alias).
  public static let toggleSidebarAlias = AppShortcut("[", modifiers: [.command, .option])
  /// Focus workspace content search.
  public static let searchWorkspace = AppShortcut("f", modifiers: [.command, .shift])
  /// Right panel tab at 0-based `index`.
  public static func rightPanelTab(_ index: Int) -> AppShortcut {
    AppShortcut(ShortcutKey(Character("\(index + 1)")), modifiers: [.command, .option])
  }

  /// New tab.
  public static let newTab = AppShortcut("t", modifiers: .command)
  /// Close the selected tab.
  public static let closeTab = AppShortcut("w", modifiers: .command)
  /// Reopen the last closed tab.
  public static let reopenClosedTab = AppShortcut("t", modifiers: [.command, .shift])
  /// Select the next tab.
  public static let nextTab = AppShortcut("}", modifiers: .command)
  /// Select the previous tab.
  public static let previousTab = AppShortcut("{", modifiers: .command)
  /// Show all tabs.
  public static let showAllTabs = AppShortcut("\\", modifiers: [.command, .shift])
  /// Toggle between session terminal and chat.
  public static let showTerminal = AppShortcut("`", modifiers: .control)
  /// Open a new shell in the selected session.
  public static let newShell = AppShortcut("t", modifiers: [.command, .option])
  /// Open a browser tab.
  public static let openBrowser = AppShortcut("b", modifiers: [.command, .option])
  /// Toggle split workspace view.
  public static let toggleSplit = AppShortcut("\\", modifiers: .command)
  /// Focus the left pane.
  public static let focusLeftPane = AppShortcut(.leftArrow, modifiers: [.command, .option])
  /// Focus the right pane.
  public static let focusRightPane = AppShortcut(.rightArrow, modifiers: [.command, .option])
  /// Focus the previous pane of a split terminal view.
  public static let previousPane = AppShortcut("{", modifiers: [.command, .option])
  /// Focus the next pane of a split terminal view.
  public static let nextPane = AppShortcut("}", modifiers: [.command, .option])
  /// Select the tab at 0-based `index` (8 selects the last tab).
  public static func selectTab(_ index: Int) -> AppShortcut {
    AppShortcut(ShortcutKey(Character("\(index + 1)")), modifiers: .command)
  }

  /// New session.
  public static let newSession = AppShortcut("n", modifiers: .command)
  /// New window.
  public static let newWindow = AppShortcut("n", modifiers: [.command, .shift])
  /// Close window.
  public static let closeWindow = AppShortcut("w", modifiers: [.command, .shift])
  /// Open Settings.
  public static let settings = AppShortcut(",", modifiers: .command)
  /// Reconnect the window's server.
  public static let reconnect = AppShortcut("r", modifiers: [.command, .option, .shift])
  /// Find.
  public static let find = AppShortcut("f", modifiers: .command)
  /// Find next.
  public static let findNext = AppShortcut("g", modifiers: .command)
  /// Find previous.
  public static let findPrevious = AppShortcut("g", modifiers: [.command, .shift])
  /// Use selection for Find.
  public static let useSelectionForFind = AppShortcut("e", modifiers: .command)
  /// Undo the last sidebar action.
  public static let undo = AppShortcut("z", modifiers: .command)

  /// Formats a shortcut in system modifier order followed by its key glyph.
  public static func text(_ shortcut: AppShortcut) -> String {
    let unshifted = shiftedKeys[shortcut.key.character]
    let modifiers = shortcut.modifiers
    var text = ""
    if modifiers.contains(.control) { text += "⌃" }
    if modifiers.contains(.option) { text += "⌥" }
    if modifiers.contains(.shift) || unshifted != nil { text += "⇧" }
    if modifiers.contains(.command) { text += "⌘" }
    return text + (unshifted ?? keyName(shortcut.key))
  }

  private static let shiftedKeys: [Character: String] = ["{": "[", "}": "]", "|": "\\"]

  /// Returns the key's display name or glyph.
  public static func keyName(_ key: ShortcutKey) -> String {
    switch key {
    case .return: "Return"
    case .tab: "Tab"
    case .escape: "Esc"
    case .space: "Space"
    case .delete: "Delete"
    case .upArrow: "↑"
    case .downArrow: "↓"
    case .leftArrow: "←"
    case .rightArrow: "→"
    default: String(key.character).uppercased()
    }
  }
}
