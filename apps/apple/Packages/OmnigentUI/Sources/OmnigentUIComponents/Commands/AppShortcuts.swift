import Foundation

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

#if os(macOS)
  /// Event flags used by AppKit for menu key equivalents.
  public typealias ShortcutModifiers = NSEvent.ModifierFlags
#else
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

/// Shared direction passed by the platform accessibility actions.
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

  /// Return, represented by a carriage return.
  public static let `return`: Self = "\r"
  /// The Tab key.
  public static let tab: Self = "\t"
  /// The Escape key.
  public static let escape: Self = "\u{1b}"
  /// The space bar.
  public static let space: Self = " "
  /// The backward Delete key.
  public static let delete: Self = "\u{7f}"
  /// The Up Arrow key.
  public static let upArrow: Self = "\u{f700}"
  /// The Down Arrow key.
  public static let downArrow: Self = "\u{f701}"
  /// The Left Arrow key.
  public static let leftArrow: Self = "\u{f702}"
  /// The Right Arrow key.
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

/// The same chord drives validation, displayed shortcut hints and the system menu.
nonisolated public struct AppShortcut: Hashable, Sendable {
  /// The printable or navigation key that triggers the command.
  public let key: ShortcutKey
  /// Modifier keys that must be held with the shortcut key.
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

/// The app's key equivalents, defined once for the menus, the buttons that bind them and the
/// Keyboard Shortcuts sheet, so the sheet shows what the keys actually do.
///
/// Shortcuts bound outside this package (the desktop menus) or by key handlers rather than
/// buttons are listed here too, so the sheet and the duplicate check cover them.
public enum AppShortcuts {
  // MARK: Navigate

  /// Command palette.
  public static let commandPalette = AppShortcut("k", modifiers: .command)
  /// The palette scoped to sessions, searching by name.
  public static let findSession = AppShortcut("s", modifiers: [.command, .option])
  /// This sheet.
  public static let keyboardShortcuts = AppShortcut("/", modifiers: .command)
  /// Back to the page shown before, as Safari and Finder go back (the web's desktop key).
  public static let goBack = AppShortcut("[", modifiers: .command)
  /// Forward to the page Back left.
  public static let goForward = AppShortcut("]", modifiers: .command)
  /// The recent-sessions switcher, held open with Control; each Tab moves down the list.
  public static let recentSessions = AppShortcut(.tab, modifiers: .control)
  /// The recent-sessions switcher, moving up the list.
  public static let recentSessionsBack = AppShortcut(.tab, modifiers: [.control, .shift])
  /// The previous session in the sidebar.
  public static let previousSession = AppShortcut(.upArrow, modifiers: [.command, .control])
  /// The next session in the sidebar.
  public static let nextSession = AppShortcut(.downArrow, modifiers: [.command, .control])

  /// The sidebar's session at a position, 0-based; 9 is the tenth (the 0 key). Command-digit
  /// selects tabs, so these take Control-Command-digit (the web's browser build moves them off
  /// it too).
  /// - Parameter index: The position, 0 to 9.
  /// - Returns: Control-Command and the digit.
  public static func sidebarSession(_ index: Int) -> AppShortcut {
    AppShortcut(
      ShortcutKey(Character("\((index + 1) % 10)")), modifiers: [.command, .control])
  }

  // MARK: Conversation

  /// Send while Return inserts a newline, or the Send button's equivalent.
  public static let send = AppShortcut(.return, modifiers: .command)
  /// The send button's alternative while the agent works (send now, or queue).
  public static let sendAlternative = AppShortcut(.return, modifiers: [.command, .option])
  /// Stop the running turn.
  public static let stopAgent = AppShortcut(".", modifiers: .command)
  /// Rename the session.
  public static let renameSession = AppShortcut("r", modifiers: [.command, .option])
  /// Mark the open session unread, or read again.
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
  /// The previous message of yours in the transcript.
  public static let previousMessage = AppShortcut(.upArrow, modifiers: [.command, .option])
  /// The next message of yours in the transcript.
  public static let nextMessage = AppShortcut(.downArrow, modifiers: [.command, .option])
  /// Dictation into the composer.
  public static let dictate = AppShortcut("v", modifiers: [.command, .option])
  /// Expand or collapse the composer's editor.
  public static let expandEditor = AppShortcut("e", modifiers: [.command, .shift])
  /// The model picker.
  public static let chooseModel = AppShortcut("m", modifiers: [.control, .shift])
  /// The next model.
  public static let cycleModel = AppShortcut("m", modifiers: [.control, .option])
  /// The next reasoning effort.
  public static let cycleEffort = AppShortcut("e", modifiers: [.control, .option])

  // MARK: View

  /// Chat and the harness terminal.
  public static let toggleViewMode = AppShortcut("\\", modifiers: [.command, .option])
  /// Split the focused terminal pane right with the default shell: Option-Shift-Command-\\
  /// (Shift turns \\ into |).
  public static let splitTerminalRight = AppShortcut("|", modifiers: [.command, .option])
  /// Split the focused terminal pane down with the default shell.
  public static let splitTerminalDown = AppShortcut("-", modifiers: [.command, .option])
  /// The right panel, from the menu bar.
  public static let toggleInspector = AppShortcut("i", modifiers: [.command, .option])
  /// The right panel, from the session header (the web's workspace sidebar key).
  public static let rightPanel = AppShortcut("]", modifiers: [.command, .option])
  /// The sessions sidebar: the system's View > Show Sidebar.
  public static let toggleSidebar = AppShortcut("s", modifiers: [.command, .control])
  /// The sessions sidebar, with the web's key.
  public static let toggleSidebarAlias = AppShortcut("[", modifiers: [.command, .option])
  /// The right panel's content search.
  public static let searchWorkspace = AppShortcut("f", modifiers: [.command, .shift])

  /// The right panel's tab at a position, 0-based.
  /// - Parameter index: The position.
  /// - Returns: Option-Command and the 1-based digit.
  public static func rightPanelTab(_ index: Int) -> AppShortcut {
    AppShortcut(ShortcutKey(Character("\(index + 1)")), modifiers: [.command, .option])
  }

  // MARK: Tabs

  /// New tab.
  public static let newTab = AppShortcut("t", modifiers: .command)
  /// Close the selected tab.
  public static let closeTab = AppShortcut("w", modifiers: .command)
  /// Reopen the last closed tab.
  public static let reopenClosedTab = AppShortcut("t", modifiers: [.command, .shift])
  /// The next tab, with Safari's Shift-Command-]. Shift turns ] into }. Control-Tab is the
  /// recent-sessions switcher, as on the web's desktop app.
  public static let nextTab = AppShortcut("}", modifiers: .command)
  /// The previous tab, with Safari's Shift-Command-[.
  public static let previousTab = AppShortcut("{", modifiers: .command)
  /// Every tab in a list.
  public static let showAllTabs = AppShortcut("\\", modifiers: [.command, .shift])
  /// A session's terminal, or back to its chat.
  public static let showTerminal = AppShortcut("`", modifiers: .control)
  /// A new shell in the selected session.
  public static let newShell = AppShortcut("t", modifiers: [.command, .option])
  /// A browser tab.
  public static let openBrowser = AppShortcut("b", modifiers: [.command, .option])
  /// Show or hide the split view.
  public static let toggleSplit = AppShortcut("\\", modifiers: .command)
  /// Focus the left pane.
  public static let focusLeftPane = AppShortcut(.leftArrow, modifiers: [.command, .option])
  /// Focus the right pane.
  public static let focusRightPane = AppShortcut(
    .rightArrow, modifiers: [.command, .option])
  /// Focus the previous pane of a split Terminal view, with the web's Option-Shift-Command-[.
  public static let previousPane = AppShortcut("{", modifiers: [.command, .option])
  /// Focus the next pane of a split Terminal view, with the web's Option-Shift-Command-].
  public static let nextPane = AppShortcut("}", modifiers: [.command, .option])

  /// The tab at a position, 0-based; 8 is the last tab.
  /// - Parameter index: The position.
  /// - Returns: Command and the 1-based digit.
  public static func selectTab(_ index: Int) -> AppShortcut {
    AppShortcut(ShortcutKey(Character("\(index + 1)")), modifiers: .command)
  }

  // MARK: Window (bound by the desktop menus)

  /// New session.
  public static let newSession = AppShortcut("n", modifiers: .command)
  /// New window.
  public static let newWindow = AppShortcut("n", modifiers: [.command, .shift])
  /// Close window.
  public static let closeWindow = AppShortcut("w", modifiers: [.command, .shift])
  /// Settings.
  public static let settings = AppShortcut(",", modifiers: .command)
  /// Reconnect the window's server.
  public static let reconnect = AppShortcut("r", modifiers: [.command, .option, .shift])
  /// Find.
  public static let find = AppShortcut("f", modifiers: .command)
  /// Find next.
  public static let findNext = AppShortcut("g", modifiers: .command)
  /// Find previous.
  public static let findPrevious = AppShortcut("g", modifiers: [.command, .shift])
  /// Use the selection for Find.
  public static let useSelectionForFind = AppShortcut("e", modifiers: .command)
  /// Undo the last sidebar action.
  public static let undo = AppShortcut("z", modifiers: .command)

  // MARK: Text

  /// How a shortcut reads in the menu bar: modifiers in the system order, then the key.
  /// - Parameter shortcut: The shortcut.
  /// - Returns: For example "⌥⌘R" or "⌃Tab".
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

  /// Keys bound by their shifted character, which the menu bar shows as Shift and the key.
  private static let shiftedKeys: [Character: String] = ["{": "[", "}": "]", "|": "\\"]

  /// The key's name or glyph.
  /// - Parameter key: The key.
  /// - Returns: For example "Return", "↑" or "K".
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
