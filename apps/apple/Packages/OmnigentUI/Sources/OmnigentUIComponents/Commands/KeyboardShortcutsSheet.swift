public import SwiftUI

/// Grouped keyboard help for the native client, built from ``AppShortcuts`` so it lists what the
/// keys do; send keys follow the composer's send preference.
public struct KeyboardShortcutsSheet: View {
  @Environment(\.dismiss) private var dismiss
  @State private var submitWithCommandReturn = ComposerPreferences.commandReturnSends
  private let nestedAgents: Bool
  private let terminalSplit: Bool
  private let quickPick: Bool
  #if os(macOS)
    private var panelDismissed: (() -> Void)?
  #else
    @Environment(\.horizontalSizeClass) private var sizeClass
  #endif

  /// Creates shortcut help.
  /// - Parameters:
  ///   - nestedAgents: The server can add nested agents, so their shortcut is listed.
  ///   - terminalSplit: The server splits Terminal views, so their shortcuts are listed where
  ///     the split shows (not at compact width).
  ///   - quickPick: The window supports the recent-session bracket shortcuts.
  public init(nestedAgents: Bool = false, terminalSplit: Bool = false, quickPick: Bool = false) {
    self.quickPick = quickPick
    self.nestedAgents = nestedAgents
    self.terminalSplit = terminalSplit
  }

  private var groups: [ShortcutGroup] {
    #if os(macOS)
      ShortcutGuide.groups(
        submitWithCommandReturn: submitWithCommandReturn, isMac: true, nestedAgents: nestedAgents,
        terminalSplit: terminalSplit, quickPick: quickPick)
    #else
      ShortcutGuide.groups(
        submitWithCommandReturn: submitWithCommandReturn, isMac: false, nestedAgents: nestedAgents,
        terminalSplit: terminalSplit && sizeClass == .regular)
    #endif
  }

  /// The shortcut reference.
  public var body: some View {
    Group {
      #if os(macOS)
        if let panelDismissed {
          MacAttachedPanel { close in
            MacShortcutPanel { close(nil) }
          } update: { [groups] panel, environment in
            panel.guide.show(groups, locale: environment.locale)
          } dismissed: {
            panelDismissed()
          }
          .frame(width: 0, height: 0)
        } else {
          MacShortcutGuide(groups: groups) { dismiss() }
            .frame(idealWidth: 540, idealHeight: 620)
        }
      #else
        MobileShortcutGuide(groups: groups) { dismiss() }
          .frame(idealWidth: 540, idealHeight: 620)
      #endif
    }
    .commandReturnPreference($submitWithCommandReturn)
  }

  #if os(macOS)
    fileprivate func attached(dismissed: @escaping () -> Void) -> Self {
      var sheet = self
      sheet.panelDismissed = dismissed
      return sheet
    }
  #endif
}

extension View {
  /// Evaluates the window's available shortcuts when its reference sheet opens.
  func keyboardShortcutSheet(
    isPresented: Binding<Bool>, guide: @escaping () -> KeyboardShortcutsSheet
  ) -> some View {
    #if os(macOS)
      background {
        if isPresented.wrappedValue {
          guide().attached { isPresented.wrappedValue = false }
        }
      }
    #else
      sheet(isPresented: isPresented, content: guide)
    #endif
  }
}
