import OmnigentPlatform
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct PlaygroundMenu {
  let model: PlaygroundModel
  let openGallery: @MainActor () -> Void

  struct Choice {
    let title: String
    var key: String = ""
    var selected: @MainActor () -> Bool = { false }
    let choose: @MainActor () -> Void
  }

  private var scenarios: [Choice] {
    PlaygroundScenario.allCases.enumerated().map { index, scenario in
      Choice(
        title: scenario.title, key: index < 9 ? String(index + 1) : "",
        selected: { model.scenario == scenario }, choose: { model.scenario = scenario })
    }
  }

  private var settings: [(String, [Choice])] {
    let preferences = model.preferences
    let transcript = preferences.transcript
    return [
      (
        "Theme",
        preferences.themes.map { theme in
          Choice(
            title: theme.name, selected: { preferences.paletteID == theme.id },
            choose: { preferences.paletteID = theme.id })
        }
      ),
      (
        "Appearance",
        AppearancePreference.allCases.map { value in
          Choice(
            title: value.title, selected: { preferences.mode == value },
            choose: { preferences.mode = value })
        }
      ),
      (
        "Transcript Style",
        TranscriptStyle.allCases.map { value in
          Choice(
            title: value.title, selected: { transcript.style == value },
            choose: { transcript.style = value })
        }
      ),
      (
        "Output Rendering",
        OutputRendering.allCases.map { value in
          Choice(
            title: value.title, selected: { transcript.outputRendering == value },
            choose: { transcript.outputRendering = value })
        }
      ),
    ]
  }
}

#if os(macOS)
  extension PlaygroundMenu {
    func install() {
      let bar = NSMenu()
      let app = NSMenu(title: "Omnigent Playground")
      app.addItem(
        withTitle: "Hide Playground", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
      app.addItem(
        withTitle: "Quit Playground", action: #selector(NSApplication.terminate(_:)),
        keyEquivalent: "q")
      let file = NSMenu(title: "File")
      file.addItem(
        withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
      let commands = OmnigentCommands(context: { NativeViewContext.activeWorkspace })
      let windows = NSMenu(title: "Window")
      windows.addItem(
        withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)),
        keyEquivalent: "m")
      windows.addItem(
        withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
      for menu in [
        app, file, editMenu(), commands.menu("Conversation", groups: [.conversation]),
        playgroundMenu(), windows,
      ] {
        bar.addItem(withTitle: menu.title, action: nil, keyEquivalent: "").submenu = menu
      }
      NSApp.mainMenu = bar
      NSApp.windowsMenu = windows
    }

    private func editMenu() -> NSMenu {
      let menu = NSMenu(title: "Edit")
      menu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
      menu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
      menu.addItem(.separator())
      menu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
      menu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
      menu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
      menu.addItem(
        withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
      return menu
    }

    private func playgroundMenu() -> NSMenu {
      let menu = NSMenu(title: "Playground")
      let open = PlaygroundItem(Choice(title: "Open Gallery", key: "g", choose: openGallery))
      open.keyEquivalentModifierMask = [.command, .shift]
      menu.addItem(open)
      menu.addItem(.separator())
      menu.addItem(.sectionHeader(title: "Scenario"))
      for choice in scenarios { menu.addItem(PlaygroundItem(choice)) }
      menu.addItem(.separator())
      for (title, choices) in settings {
        let submenu = NSMenu(title: title)
        for choice in choices { submenu.addItem(PlaygroundItem(choice)) }
        menu.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = submenu
      }
      return menu
    }
  }

  nonisolated private final class PlaygroundItem: NSMenuItem, NSMenuItemValidation {
    private let choice: PlaygroundMenu.Choice

    @MainActor init(_ choice: PlaygroundMenu.Choice) {
      self.choice = choice
      super.init(title: choice.title, action: #selector(selectChoice), keyEquivalent: choice.key)
      target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    @MainActor func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
      state = choice.selected() ? .on : .off
      return true
    }

    @MainActor @objc private func selectChoice() { choice.choose() }
  }
#else
  extension PlaygroundMenu {
    var menu: UIMenu {
      let open = UIAction(title: "Open Gallery") { _ in openGallery() }
      let scenario = UIMenu(
        title: "Scenario", options: .displayInline, children: scenarios.map(action))
      return UIMenu(
        title: "Playground",
        children: [open, scenario]
          + settings.map { title, choices in
            UIMenu(title: title, children: choices.map(action))
          })
    }

    private func action(_ choice: Choice) -> UIAction {
      UIAction(title: choice.title, state: choice.selected() ? .on : .off) { _ in
        choice.choose()
        UIMenuSystem.main.setNeedsRebuild()
      }
    }

    var scenarioKeys: [String] { scenarios.map(\.key).filter { !$0.isEmpty } }
    func select(key: String) { scenarios.first { $0.key == key }?.choose() }
  }
#endif
