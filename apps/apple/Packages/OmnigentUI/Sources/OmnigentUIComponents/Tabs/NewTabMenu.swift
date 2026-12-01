import SwiftUI

/// The strip's + button: a menu of what opens in the session's new tab (``TabActions/newTabMenu``),
/// or the New Tab page when the window has no such menu.
struct NewTabButton: View {
  let actions: TabActions

  var body: some View {
    // Read here, so what the menu offers updates this button rather than the strip.
    if let options = actions.newTabMenu?(), options.actions.offersLaunchers(in: options.state) {
      Menu {
        NewTabMenu(options: options)
      } label: {
        label
      }
      .menuStyle(.button)
      .buttonStyle(.plain)
      .menuIndicator(.hidden)
      .fixedSize()
      .modifier(NewTabButtonStyle(help: "Open a side chat, terminal or browser in a new tab"))
    } else {
      Button(action: actions.newTab) { label }
        .buttonStyle(.plain)
        .modifier(NewTabButtonStyle(help: "New tab (Command-T)"))
    }
  }

  private var label: some View {
    Image(systemName: "plus")
      .accessibilityLabel("New tab")
      .font(.system(size: 13, weight: .medium))
      .frame(width: 26, height: 26)
      .contentShape(Rectangle())
      .touchTarget(width: 26, height: 26)
  }
}

private struct NewTabButtonStyle: ViewModifier {
  let help: String

  func body(content: Content) -> some View {
    content
      .foregroundStyle(.secondary)
      .hoverHighlight()
      .help(help)
      .accessibilityLabel("New tab")
      .accessibilityIdentifier("tab-new")
  }
}

/// The + button's menu: what the New Tab page offers, each opening in a new tab of the session.
/// Terminal opens the remembered terminal (``PreferredTerminal``); another one chosen here
/// becomes the remembered one, as on the web.
struct NewTabMenu: View {
  let options: NewTabOptions
  @AppStorage(PreferredTerminal.key) private var preferredTerminal: String?

  var body: some View {
    ForEach(options.launchers(preferred: preferredTerminal)) { launcher in
      let button = Button(launcher.menuTitle, systemImage: launcher.symbol) {
        launcher.open(using: options.actions)
      }
      .disabled(!launcher.enabled)
      .accessibilityIdentifier("tab-new-\(launcher.id)")
      switch launcher {
      case .remote, .recovery:
        button.help(launcher.detail)
      default:
        button
      }
      if !launcher.choices.isEmpty { alternatives(launcher) }
    }
  }

  @ViewBuilder private func alternatives(_ launcher: NewTabLauncher) -> some View {
    switch launcher {
    case .terminal(_, let selected):
      Menu("Other Terminals", systemImage: "terminal") {
        ForEach(launcher.choices.filter { $0 != selected }, id: \.self) { name in
          Button(name) {
            preferredTerminal = name
            options.actions.newTerminal?(name)
          }
          .accessibilityIdentifier("tab-new-terminal-\(name)")
        }
      }.accessibilityIdentifier("tab-new-other-terminals")
    case .remote:
      Menu("Other Browser Profiles", systemImage: "person.2") {
        ForEach(launcher.choices, id: \.self) { profile in
          Button(profile) { options.actions.openRemoteBrowser?(profile) }
            .accessibilityIdentifier("tab-new-remote-browser-\(profile)")
        }
      }.accessibilityIdentifier("tab-new-remote-browser-profiles")
    default:
      EmptyView()
    }
  }
}
