import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// What a session's split Terminal view offers its owner (`splittable_terminal_view_ui`): Split
/// Right and Split Down with a shell the agent declares, and Close Pane.
public struct TerminalSplitControls {
  /// The session's split.
  public let panes: TerminalSplitPanes
  /// The shells a split can start, the default (the remembered one) first.
  public var shells: [String]
  /// A shell is being created or closed, so the split actions wait.
  public var isBusy: Bool
  /// Starts `shell` and splits the focused pane with it along `axis`.
  public var split: @MainActor (TerminalSplitAxis, String) -> Void
  /// Closes a shell pane: asks before ending a running shell, and drops a pane whose shell is
  /// gone.
  public var close: @MainActor (TerminalPaneKey) -> Void

  /// Creates the controls.
  /// - Parameters:
  ///   - panes: The session's split.
  ///   - shells: The shells, default first.
  ///   - isBusy: A create or close is in flight.
  ///   - split: Splits with a new shell.
  ///   - close: Closes a shell pane.
  public init(
    panes: TerminalSplitPanes, shells: [String], isBusy: Bool,
    split: @escaping @MainActor (TerminalSplitAxis, String) -> Void,
    close: @escaping @MainActor (TerminalPaneKey) -> Void
  ) {
    self.panes = panes
    self.shells = shells
    self.isBusy = isBusy
    self.split = split
    self.close = close
  }

  /// Adds the Conversation menu's split items: listed while the session offers the split,
  /// enabled while its Terminal view shows (as the web's chords work only with its buttons).
  /// - Parameters:
  ///   - actions: The menu's actions.
  ///   - isShown: The Terminal view shows.
  public func addCommands(to actions: inout SessionCommandActions, isShown: Bool) {
    actions.offersTerminalSplit = true
    guard isShown else { return }
    if !isBusy, let shell = shells.first {
      actions.splitTerminalRight = { split(.columns, shell) }
      actions.splitTerminalDown = { split(.rows, shell) }
    }
    guard let state = panes.state else { return }
    let panes = panes
    actions.nextTerminalPane = { panes.cycle(by: 1) }
    actions.previousTerminalPane = { panes.cycle(by: -1) }
    if state.focused != .agent {
      let focused = state.focused
      actions.closeTerminalPane = { close(focused) }
    }
  }
}

/// The Terminal view's toolbar items: Split Right and Split Down, each a menu of the shells
/// with the default first, and Close Pane while a shell pane has the focus.
struct TerminalSplitToolbarItems {
  let controls: TerminalSplitControls

  /// The toolbar widths the items take, in button widths.
  static let width = 3

  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(.horizontal, spacing: 4, alignment: .center)
    stack.append(menu("Split Right", symbol: "rectangle.split.2x1", axis: .columns, in: context))
    stack.append(menu("Split Down", symbol: "rectangle.split.1x2", axis: .rows, in: context))
    if let focused = controls.panes.state?.focused, focused != .agent {
      let close = ContentAction(
        "Close Pane", symbol: "xmark.rectangle", iconOnly: true, in: context
      ) {
        controls.close(focused)
      }
      close.explain("Close the focused shell pane")
      stack.append(close.named("terminal-close-pane"))
    }
    return stack
  }

  private func menu(
    _ title: String, symbol: String, axis: TerminalSplitAxis, in context: NativeViewContext
  ) -> NativeView {
    let shortcut =
      axis == .columns ? AppShortcuts.splitTerminalRight : AppShortcuts.splitTerminalDown
    let button = contentMenu(title, symbol: symbol, in: context) {
      controls.shells.enumerated().map { index, shell in
        .action(
          .init(title: index == 0 ? "\(shell) (default)" : shell) { controls.split(axis, shell) })
      }
    }
    button.isEnabled = context.isEnabled && !controls.isBusy && !controls.shells.isEmpty
    button.explain("\(title) (\(AppShortcuts.text(shortcut)))")
    return button.named(axis == .columns ? "terminal-split-right" : "terminal-split-down")
  }
}
