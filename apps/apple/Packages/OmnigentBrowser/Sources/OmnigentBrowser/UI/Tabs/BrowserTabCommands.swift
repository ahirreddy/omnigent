#if os(macOS)
  import OmnigentPlatform
  public import SwiftUI

  /// Menu commands for the focused browser tab, for apps that put browser actions in the menu
  /// bar. Add to a scene's `.commands`; `BrowserTabContentView` publishes the focused tab. Every
  /// item is disabled while no browser tab is focused, so the app's own shortcuts win elsewhere.
  public struct BrowserTabCommands: Commands {
    @WindowCommandValue(\.browserTab) private var tab
    @WindowCommandValue(\.browserTabSheet) private var sheet
    private let includesFindAndZoom: Bool

    /// Creates the commands.
    /// - Parameter includesFindAndZoom: Include Find and Zoom; pass `false` when the app's Edit
    ///   and View menus already route Command-F, Command-G and Command-0/+/- to the page.
    public init(includesFindAndZoom: Bool = true) {
      self.includesFindAndZoom = includesFindAndZoom
    }

    /// The menus.
    public var body: some Commands {
      CommandMenu("Browser") {
        BrowserTabCommandItems(
          tab: tab, sheet: sheet, includesFindAndZoom: includesFindAndZoom)
      }
    }
  }

  /// The Browser menu's items, disabled while no browser tab is focused.
  struct BrowserTabCommandItems: View {
    let tab: BrowserTabModel?
    let sheet: Binding<BrowserTabSheet?>?
    let includesFindAndZoom: Bool

    var body: some View {
      Group { items }.disabled(tab == nil)
    }

    @ViewBuilder private var items: some View {
      Button("Open Location") { tab?.focusOmnibox() }
        .keyboardShortcut("l")
      Button("Reload Page") { tab?.reload() }
        .keyboardShortcut("r")
      Button("Reload Ignoring Cache") { tab?.reloadIgnoringCache() }
        .keyboardShortcut("r", modifiers: [.command, .shift])
      if includesFindAndZoom {
        Divider()
        Button("Find…") { tab?.findSeedingSelection() }
          .keyboardShortcut("f")
        Button("Find Next") { Task { await tab?.findNext(forward: true) } }
          .keyboardShortcut("g")
        Button("Find Previous") { Task { await tab?.findNext(forward: false) } }
          .keyboardShortcut("g", modifiers: [.command, .shift])
        Divider()
        Button("Zoom In") { tab?.zoomIn() }
          .keyboardShortcut("+")
        Button("Zoom Out") { tab?.zoomOut() }
          .keyboardShortcut("-")
        Button("Actual Size") { tab?.resetZoom() }
          .keyboardShortcut("0")
      }
      if let tab, tab.offersDesignTools {
        Divider()
        ForEach(BrowserDesignTool.allCases, id: \.self) { tool in
          Toggle(
            tool.title,
            isOn: Binding(
              get: { tab.designTools.tool == tool }, set: { _ in tab.designTools.toggle(tool) }))
        }
      }
      if let tab, !tab.extensionCommands.isEmpty {
        Divider()
        BrowserExtensionCommandItems(tab: tab)
      }
      Divider()
      Button(tab?.isMuted == true ? "Unmute Tab" : "Mute Tab") { tab?.toggleMute() }
      Button("Bookmark This Page") { tab?.toggleBookmark() }
        .keyboardShortcut("d")
      Button("Show History") { sheet?.wrappedValue = .history }
        .keyboardShortcut("y")
      Button("Show Bookmarks") { sheet?.wrappedValue = .bookmarks }
      Button("Clear Browsing Data…") { sheet?.wrappedValue = .clearData }
      Divider()
      Button("Print…") { tab?.printPage() }
        .keyboardShortcut("p")
      Button("View Source") { tab?.viewSource() }
        .keyboardShortcut("u", modifiers: [.command, .option])
      Button("Developer Tools") { tab?.showDevTools() }
        .keyboardShortcut("i", modifiers: [.command, .option])
    }
  }

  /// The loaded extensions' keyboard commands, with their suggested shortcuts. Chromium has no
  /// window to catch them in, so the menu bar does and the tab runs them.
  struct BrowserExtensionCommandItems: View {
    let tab: BrowserTabModel

    var body: some View {
      ForEach(tab.extensionCommands) { entry in
        let title = entry.command.opensPopup ? "Open" : entry.command.summary
        let item = Button("\(entry.item.name): \(title.isEmpty ? entry.command.name : title)") {
          tab.runExtensionCommand(entry.command, of: entry.item)
        }
        if let shortcut = entry.command.shortcut, let key = Self.key(shortcut) {
          item.keyboardShortcut(key, modifiers: Self.modifiers(shortcut))
        } else {
          item
        }
      }
    }

    static let namedKeys: [String: KeyEquivalent] = [
      "up": .upArrow, "down": .downArrow, "left": .leftArrow, "right": .rightArrow,
      "home": .home, "end": .end, "pageup": .pageUp, "pagedown": .pageDown,
      "delete": .deleteForward, "space": .space, "comma": ",", "period": ".",
    ]

    static func key(_ shortcut: BrowserExtensionShortcut) -> KeyEquivalent? {
      if let named = namedKeys[shortcut.key] { return named }
      return shortcut.key.count == 1 ? shortcut.key.first.map { KeyEquivalent($0) } : nil
    }

    static func modifiers(_ shortcut: BrowserExtensionShortcut) -> EventModifiers {
      var modifiers: EventModifiers = []
      if shortcut.command { modifiers.insert(.command) }
      if shortcut.control { modifiers.insert(.control) }
      if shortcut.option { modifiers.insert(.option) }
      if shortcut.shift { modifiers.insert(.shift) }
      return modifiers
    }
  }
#endif
