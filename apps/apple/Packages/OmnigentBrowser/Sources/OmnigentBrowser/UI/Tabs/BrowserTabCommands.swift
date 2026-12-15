#if os(macOS)
  public import AppKit
  typealias BrowserModifiers = NSEvent.ModifierFlags
#else
  import UIKit
  typealias BrowserModifiers = UIKeyModifierFlags
#endif

/// The same command table backs the menu bar and the tab-local shortcuts.
struct BrowserKeyCommand {
  let title: String
  let key: String
  let modifiers: BrowserModifiers
  let perform: (BrowserTabController) -> Void

  init(
    _ title: String, _ key: String, _ modifiers: BrowserModifiers = .command,
    perform: @escaping (BrowserTabController) -> Void
  ) {
    self.title = title
    self.key = key
    self.modifiers = modifiers
    self.perform = perform
  }

  #if os(macOS)
    static let alternate: BrowserModifiers = [.command, .option]
  #else
    static let alternate: BrowserModifiers = [.command, .alternate]
  #endif

  static let navigation: [Self] = [
    Self("Open Location", "l") { $0.model.focusOmnibox() },
    Self("Reload Page", "r") { $0.model.reload() },
    Self("Reload Ignoring Cache", "r", [.command, .shift]) { $0.model.reloadIgnoringCache() },
  ]
  static let find: [Self] = [
    Self("Find…", "f") { $0.model.findSeedingSelection() },
    Self("Find Next", "g") { tab in Task { await tab.model.findNext(forward: true) } },
    Self("Find Previous", "g", [.command, .shift]) { tab in
      Task { await tab.model.findNext(forward: false) }
    },
  ]
  static let zoom: [Self] = [
    Self("Zoom In", "+") { $0.model.zoomIn() },
    Self("Zoom Out", "-") { $0.model.zoomOut() },
    Self("Actual Size", "0") { $0.model.resetZoom() },
  ]
  static let library: [Self] = [
    Self("Bookmark This Page", "d") { $0.model.toggleBookmark() },
    Self("Show History", "y") { $0.presentSheet(.history) },
  ]
  static let page: [Self] = [
    Self("Print…", "p") { $0.model.printPage() },
    Self("View Source", "u", alternate) { $0.model.viewSource() },
    Self("Developer Tools", "i", alternate) { $0.model.showDevTools() },
  ]
  static let shortcuts: [Self] =
    navigation + find + zoom + library + page + [
      Self("Zoom In", "=") { $0.model.zoomIn() },
      Self("Reset Text Size", "0", .control) { $0.model.resetZoom() },
    ]
}

#if os(macOS)
  nonisolated final class BrowserMenuItem: NSMenuItem {
    private let run: @MainActor () -> Void

    @MainActor init(
      title: String, key: String = "", modifiers: NSEvent.ModifierFlags = .command,
      action: @escaping @MainActor () -> Void
    ) {
      run = action
      super.init(title: title, action: #selector(invoke), keyEquivalent: key)
      keyEquivalentModifierMask = modifiers
      target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    @MainActor @objc private func invoke() { if isEnabled { run() } }
  }

  /// The active browser tab's native menu. Other windows keep their own key equivalents.
  public nonisolated final class BrowserTabMenu: NSMenu, NSMenuDelegate {
    private let activeTab: @MainActor () -> BrowserTabController?
    private let includesFindAndZoom: Bool
    private weak var renderedTab: BrowserTabController?
    private var extensionIDs: [String] = []
    private var prepareForShortcut: @MainActor () -> Bool = { false }

    /// Omit Find and Zoom when the app's Edit and View menus already route them.
    @MainActor public init(
      includesFindAndZoom: Bool = true, activeTab: @escaping @MainActor () -> BrowserTabController?
    ) {
      self.includesFindAndZoom = includesFindAndZoom
      self.activeTab = activeTab
      super.init(title: "Browser")
      delegate = self
      autoenablesItems = false
      prepareForShortcut = { [weak self] in
        guard let self, let tab else { return false }
        if tab !== renderedTab || extensionIDs != tab.model.extensionCommands.map(\.id) {
          rebuild()
        }
        return true
      }
      rebuild()
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    @MainActor private var tab: BrowserTabController? {
      guard let current = activeTab(), current.commandsActive else { return nil }
      return current
    }

    /// Refreshes checkmarks, the mute label and the current profile's extension commands.
    @MainActor public func menuNeedsUpdate(_ menu: NSMenu) { rebuild() }

    /// AppKit can route a shortcut before opening the menu in the newly selected tab.
    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
      let prepare = prepareForShortcut
      let active = MainActor.assumeIsolated { prepare() }
      return active && super.performKeyEquivalent(with: event)
    }

    @MainActor private func rebuild() {
      let current = tab
      renderedTab = current
      let model = current?.model
      removeAllItems()
      add(BrowserKeyCommand.navigation)
      if includesFindAndZoom {
        addItem(.separator())
        add(BrowserKeyCommand.find)
        addItem(.separator())
        add(BrowserKeyCommand.zoom)
      }
      if let model { addTools(for: model) }
      addItem(.separator())
      add(model?.isMuted == true ? "Unmute Tab" : "Mute Tab") { $0.model.toggleMute() }
      add(BrowserKeyCommand.library)
      add("Show Bookmarks") { $0.presentSheet(.bookmarks) }
      add("Clear Browsing Data…") { $0.presentSheet(.clearData) }
      addItem(.separator())
      add(BrowserKeyCommand.page)
      for item in items where !item.isSeparatorItem { item.isEnabled = current != nil }
    }

    @MainActor private func add(_ commands: [BrowserKeyCommand]) {
      for command in commands {
        let item = BrowserMenuItem(
          title: command.title, key: command.key, modifiers: command.modifiers
        ) { [weak self] in
          if let tab = self?.tab { command.perform(tab) }
        }
        addItem(item)
      }
    }

    @MainActor private func add(_ title: String, action: @escaping (BrowserTabController) -> Void) {
      addItem(
        BrowserMenuItem(title: title) { [weak self] in
          if let tab = self?.tab { action(tab) }
        })
    }

    @MainActor private func addTools(for model: BrowserTabModel) {
      if model.offersDesignTools {
        addItem(.separator())
        for tool in BrowserDesignTool.allCases {
          add(tool.title) { $0.model.designTools.toggle(tool) }
          items.last?.state = model.designTools.tool == tool ? .on : .off
        }
      }
      let entries = model.extensionCommands
      extensionIDs = entries.map(\.id)
      if !entries.isEmpty { addItem(.separator()) }
      for entry in entries {
        let command = entry.command
        let title = command.opensPopup ? "Open" : command.summary
        let label = "\(entry.item.name): \(title.isEmpty ? command.name : title)"
        let shortcut = command.shortcut
        let key = shortcut.flatMap(BrowserExtensionCommandItems.key) ?? ""
        let modifiers = shortcut.map(BrowserExtensionCommandItems.modifiers) ?? []
        addItem(
          BrowserMenuItem(title: label, key: key, modifiers: modifiers) { [weak self] in
            self?.tab?.model.runExtensionCommand(command, of: entry.item)
          })
      }
    }
  }

  enum BrowserExtensionCommandItems {
    static let namedKeys: [String: String] = [
      "up": "\u{f700}", "down": "\u{f701}", "left": "\u{f702}", "right": "\u{f703}",
      "home": "\u{f729}", "end": "\u{f72b}", "pageup": "\u{f72c}", "pagedown": "\u{f72d}",
      "delete": "\u{f728}", "space": " ", "comma": ",", "period": ".",
    ]

    static func key(_ shortcut: BrowserExtensionShortcut) -> String? {
      if let named = namedKeys[shortcut.key] { return named }
      return shortcut.key.count == 1 ? shortcut.key : nil
    }

    static func modifiers(_ shortcut: BrowserExtensionShortcut) -> NSEvent.ModifierFlags {
      var modifiers: NSEvent.ModifierFlags = []
      if shortcut.command { modifiers.insert(.command) }
      if shortcut.control { modifiers.insert(.control) }
      if shortcut.option { modifiers.insert(.option) }
      if shortcut.shift { modifiers.insert(.shift) }
      return modifiers
    }
  }
#endif
