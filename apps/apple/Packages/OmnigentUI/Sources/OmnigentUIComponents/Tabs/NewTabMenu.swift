import SwiftUI

/// The strip's + button: a menu of what opens in the session's new tab (``TabActions/newTabMenu``),
/// or the New Tab page when the window has no such menu.
struct NewTabButton: View {
  let actions: TabActions
  @AppStorage(PreferredTerminal.key) private var preferredTerminal: String?
  @Environment(\.locale) private var locale

  var body: some View {
    // Read here, so what the menu offers updates this button rather than the strip.
    if let options = actions.newTabMenu?(), options.actions.offersLaunchers(in: options.state) {
      let preferred = preferredTerminal
      let entries = {
        options.menuEntries(preferred: preferred, locale: locale) { preferredTerminal = $0 }
      }
      #if os(macOS)
        MacNewTabMenu(entries: entries)
          .frame(width: 26, height: 26)
          .modifier(NewTabButtonStyle(help: "Open a side chat, terminal or browser in a new tab"))
      #else
        MobileNewTabMenu(entries: entries)
          .frame(width: 26, height: 26)
          .touchTarget(width: 26, height: 26)
          .modifier(NewTabButtonStyle(help: "Open a side chat, terminal or browser in a new tab"))
      #endif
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
