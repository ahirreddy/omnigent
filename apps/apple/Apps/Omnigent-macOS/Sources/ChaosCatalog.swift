#if DEBUG
  import AppKit

  @MainActor
  enum ChaosMenu {
    typealias Mods = NSEvent.ModifierFlags
    struct Item {
      let path: String
      let menu: NSMenu
      let index: Int
    }
    struct Shortcut {
      let name: String
      let key: ChaosKey
      let modifiers: Mods
    }
    private static let blocked = [
      "Quit", "Hide", "Services", "Check for Updates", "Sign Out", "Log Out", "Dictation",
      "Emoji", "Print", "Help", "Debug", "Open…", "Open...", "Export", "Import", "Save As",
      "Reveal", "Finder", "Share", "AutoFill", "Install", "Local Server", "Speech", "Writing Tools",
      "Open in", "Choose", "Attach", "Upload",
    ]

    static func items() -> [Item] {
      guard let main = NSApp.mainMenu else { return [] }
      var found: [Item] = []
      for top in main.items {
        if let menu = top.submenu {
          collect(menu, path: top.title.isEmpty ? "App" : top.title, depth: 1, into: &found)
        }
      }
      return found
    }
    private static func collect(_ menu: NSMenu, path: String, depth: Int, into found: inout [Item])
    {
      menu.update()
      for (index, item) in menu.items.enumerated()
      where !item.isSeparatorItem && !item.isHidden && !item.title.isEmpty {
        let itemPath = "\(path) > \(item.title)"
        guard !blocked.contains(where: { itemPath.localizedCaseInsensitiveContains($0) }) else {
          continue
        }
        if let submenu = item.submenu {
          if depth < 3 { collect(submenu, path: itemPath, depth: depth + 1, into: &found) }
        } else if item.isEnabled {
          found.append(Item(path: itemPath, menu: menu, index: index))
        }
      }
    }
    static let shortcuts: [Shortcut] = {
      let cmd: Mods = .command
      let opt: Mods = [.command, .option]
      let shift: Mods = [.command, .shift]
      let ctrl: Mods = .control
      let charSpecs: [(String, Character, Mods)] = [
        ("palette", "k", cmd), ("find session", "s", opt), ("shortcuts", "/", cmd),
        ("previous session", "[", cmd), ("next session", "]", cmd), ("stop", ".", cmd),
        ("rename", "r", opt), ("view mode", "\\", opt), ("inspector", "i", opt),
        ("right panel", "]", opt), ("sidebar", "s", [.command, .control]),
        ("sidebar alias", "[", opt), ("search workspace", "f", shift),
        ("expand editor", "e", shift), ("choose model", "m", [.control, .shift]),
        ("cycle model", "m", [.control, .option]), ("cycle effort", "e", [.control, .option]),
        ("focus composer", "l", [.control, .shift]), ("new tab", "t", cmd),
        ("close tab", "w", cmd), ("reopen tab", "t", shift), ("all tabs", "\\", shift),
        ("terminal", "`", ctrl), ("new shell", "t", opt), ("browser", "b", opt),
        ("split", "\\", cmd), ("previous pane", "[", [.command, .option, .shift]),
        ("next pane", "]", [.command, .option, .shift]), ("new session", "n", cmd),
        ("new window", "n", shift), ("settings", ",", cmd),
        ("reconnect", "r", [.command, .option, .shift]), ("find", "f", cmd),
        ("find next", "g", cmd), ("find previous", "g", shift), ("selection for find", "e", cmd),
        ("zoom in", "=", cmd), ("zoom out", "-", cmd), ("actual size", "0", cmd),
        ("undo", "z", cmd), ("redo", "z", shift), ("select all", "a", cmd),
        ("copy", "c", cmd), ("cut", "x", cmd), ("paste", "v", cmd), ("close window", "w", shift),
      ]
      let digitSpecs: [(String, Mods)] = [
        ("tab", cmd), ("right panel tab", opt), ("pinned", [.command, .control]),
      ]
      let digits = (1...9).flatMap { digit in
        digitSpecs.map {
          Shortcut(name: "\($0) \(digit)", key: .shortcut(Character("\(digit)")), modifiers: $1)
        }
      }
      let keySpecs: [(String, ChaosKey, Mods)] = [
        ("send", .returnKey, cmd), ("send alternative", .returnKey, opt),
        ("jump to latest", .downArrow, cmd), ("jump to first", .upArrow, cmd),
        ("previous message", .upArrow, opt), ("next message", .downArrow, opt),
        ("left pane", .leftArrow, opt), ("right pane", .rightArrow, opt),
        ("next tab", .tab, ctrl), ("previous tab", .tab, [.control, .shift]),
      ]
      return charSpecs.map { Shortcut(name: $0, key: .shortcut($1), modifiers: $2) } + digits
        + keySpecs.map { Shortcut(name: $0, key: $1, modifiers: $2) }
    }()
  }

  enum ChaosText {
    static let snippets = [
      "hello", "Summarize the notes", "/", "/help", "@", "@notes", "**bold** and `code`",
      "```swift\nlet x = 1\n```", "# Heading", "- [ ] task", "| a | b |\n|---|---|", "é",
      "naïve café", "漢字かな", "🙂👍🏽", "مرحبا", " ", "    ", "a\tb", "x",
      "ls -la", "echo chaos", "https://example.com", String(repeating: "long ", count: 60),
    ]
    static func paste(lines: Int, seed: UInt64) -> String {
      var generator = SplitMix(seed: seed)
      let pieces = snippets + ["", "> quote", "1. first", "    indented code", "<b>html</b>"]
      return (0..<max(1, lines)).map { "\($0) \(pieces[generator.int(below: pieces.count)])" }
        .joined(separator: "\n")
    }
  }

  @MainActor
  enum ChaosTargets {
    struct Control {
      let point: CGPoint
      let name: String
      let element: any NSAccessibilityProtocol
    }
    private static let roles: Set<NSAccessibility.Role> = [
      .button, .link, .checkBox, .radioButton, .popUpButton, .menuButton, .row, .cell,
      .textField, .textArea, .slider, .disclosureTriangle, .incrementor, .comboBox, .tabGroup,
      .image, .staticText, .scrollBar, .splitter,
    ]
    private static var isTreeBuilt = false

    static func buildAccessibilityTree() {
      guard !isTreeBuilt else { return }
      isTreeBuilt = true
      _ = unsafe NSApp.perform(
        NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true,
        with: "AXEnhancedUserInterface")
    }
    static func textControls(in window: NSWindow) -> [Control] {
      controls(in: window).filter {
        $0.name.hasPrefix("AXTextField") || $0.name.hasPrefix("AXTextArea")
      }
    }
    static func controls(in window: NSWindow, limit: Int = 4000) -> [Control] {
      buildAccessibilityTree()
      var found: [Control] = []
      let bounds = window.contentView?.bounds ?? .zero
      _ = walk(window, limit: limit) { _, element in
        guard let element, let role = element.accessibilityRole(), roles.contains(role) else {
          return
        }
        let frame = element.accessibilityFrame()
        guard frame.width > 1, frame.height > 1 else { return }
        let center = window.convertPoint(fromScreen: CGPoint(x: frame.midX, y: frame.midY))
        guard bounds.contains(center) else { return }
        found.append(Control(point: center, name: describe(element, role: role), element: element))
      }
      return found
    }
    static func census(of window: NSWindow, limit: Int = 4000) -> String {
      var counts: [String: Int] = [:]
      let visited = walk(window, limit: limit) { item, element in
        let key =
          element.map { $0.accessibilityRole()?.rawValue ?? "\(Swift.type(of: $0)) without a role" }
          ?? "\(Swift.type(of: item))"
        counts[key, default: 0] += 1
      }
      let common = counts.sorted { $0.value > $1.value }.prefix(6)
      return "\(visited) elements: "
        + common.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
    }
    private static func walk(
      _ window: NSWindow, limit: Int, visit: (Any, (any NSAccessibilityProtocol)?) -> Void
    ) -> Int {
      var (queue, visited): ([Any], Int) = (window.accessibilityChildren() ?? [], 0)
      while visited < queue.count, visited < limit {
        let item = queue[visited]
        visited += 1
        let element = ChaosLegacyElement.element(item)
        if let children = element?.accessibilityChildren() { queue += children }
        visit(item, element)
      }
      return visited
    }
    private static func describe(_ element: any NSAccessibilityProtocol, role: NSAccessibility.Role)
      -> String
    {
      let identifier = element.accessibilityIdentifier() ?? ""
      let label = element.accessibilityLabel() ?? ""
      return "\(role.rawValue) \(identifier.isEmpty ? "" : "#\(identifier) ")\(label.prefix(40))"
    }
  }
#endif
