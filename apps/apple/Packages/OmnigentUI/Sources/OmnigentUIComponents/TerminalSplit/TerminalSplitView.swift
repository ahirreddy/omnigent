public import Foundation
public import Observation
public import OmnigentPlatform
import os

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// One session's split Terminal view (`splittable_terminal_view_ui`), kept on this device per
/// session as the web keeps it per browser. Shared by the toolbar's split actions and the view.
@Observable
public final class TerminalSplitPanes {
  /// The session.
  public let sessionID: String
  /// The split; `nil` shows the unsplit view.
  public private(set) var state: TerminalSplitState?
  /// The shell pane whose Close Pane waits for "Close shell?".
  public var closingShell: String?

  @ObservationIgnored private let defaults: UserDefaults
  /// Shells seen in the list since it was last empty: one that leaves the list is gone.
  @ObservationIgnored private var seenShells: Set<String> = []

  /// The `UserDefaults` key prefix; the session id follows it.
  static let keyPrefix = "omnigent:terminal-split:"

  /// The session's split as this device left it.
  /// - Parameters:
  ///   - sessionID: The session.
  ///   - defaults: Where it is kept.
  public init(sessionID: String, defaults: UserDefaults = .standard) {
    self.sessionID = sessionID
    self.defaults = defaults
    state = Self.restore(defaults.data(forKey: Self.keyPrefix + sessionID))
  }

  /// A malformed or invalid saved split restores as unsplit, as on the web.
  private static func restore(_ data: Data?) -> TerminalSplitState? {
    guard let data else { return nil }
    do {
      let saved = try JSONDecoder().decode(TerminalSplitState.self, from: data)
      return TerminalSplitState(layout: saved.layout, focused: saved.focused)
    } catch {
      logger.error(
        "A saved terminal split did not decode: \(String(describing: error), privacy: .public)")
      return nil
    }
  }

  private static let logger = Logger(subsystem: "ai.omnigent.app", category: "terminal-split")

  /// Splits the focused pane with a new shell, which takes the focus.
  public func split(with shellID: String, axis: TerminalSplitAxis) {
    update(TerminalSplitState.splitting(state, with: shellID, axis: axis))
  }

  /// Drops a pane; its sibling takes the space.
  public func remove(_ key: TerminalPaneKey) {
    update(state?.removing(key))
  }

  /// Resizes the split at `path`.
  public func resize(at path: [Int], to ratio: Double) {
    update(state?.resizing(at: path, to: ratio))
  }

  /// Focuses a pane, as clicking into it does.
  public func focus(_ key: TerminalPaneKey) {
    update(state?.focusing(key))
  }

  /// Focuses the next pane (`step` 1) or the previous one (-1), wrapping.
  public func cycle(by step: Int) {
    update(state?.cycling(by: step))
  }

  /// Follows the session's terminal list: a shell pane whose terminal was in an earlier list
  /// and has left it is dropped. One never seen waits, as an emptied list refills a terminal at
  /// a time.
  /// - Parameter listedTerminalIDs: Every terminal the list holds now, the agent's included.
  public func follow(listedTerminalIDs: Set<String>) {
    if listedTerminalIDs.isEmpty {
      seenShells = []
      return
    }
    let seen = seenShells
    update(state?.reconciled(liveShellIDs: listedTerminalIDs) { seen.contains($0) })
    seenShells.formUnion(listedTerminalIDs)
  }

  /// Drops the shell panes an authoritative read of the list doesn't hold.
  /// - Parameter terminalIDs: Every terminal the session has.
  public func prune(keeping terminalIDs: Set<String>) {
    update(state?.reconciled(liveShellIDs: terminalIDs) { _ in true })
    seenShells.formUnion(terminalIDs)
  }

  private func update(_ next: TerminalSplitState?) {
    guard next != state else { return }
    state = next
    let key = Self.keyPrefix + sessionID
    guard let next else {
      defaults.removeObject(forKey: key)
      return
    }
    do {
      defaults.set(try JSONEncoder().encode(next), forKey: key)
    } catch {
      // The split lasts until the app quits; the last saved one stays.
      Self.logger.error(
        "Could not save a terminal split: \(String(describing: error), privacy: .public)")
    }
  }
}

/// Every session's ``TerminalSplitPanes``, one per session for the app's lifetime, so a
/// window's toolbar and its chat share a session's split.
public final class TerminalSplitRegistry {
  /// The app's.
  public static let shared = TerminalSplitRegistry()

  private var panes: [String: TerminalSplitPanes] = [:]
  /// Where the splits are kept, and the remembered shell (``PreferredTerminal``).
  public let defaults: UserDefaults

  /// A registry over `defaults`.
  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  /// The session's split.
  public func panes(of sessionID: String) -> TerminalSplitPanes {
    if let existing = panes[sessionID] { return existing }
    let created = TerminalSplitPanes(sessionID: sessionID, defaults: defaults)
    panes[sessionID] = created
    return created
  }
}

// MARK: - TerminalSplitControls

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

// MARK: - TerminalSplitView

/// A session's Terminal view, split into panes by a ``TerminalSplitState`` or showing the
/// agent's pane alone. Panes stay one flat list keyed by pane, so a split never rebuilds a live
/// terminal. Unfocused panes dim, as a Mac terminal's splits do.
public struct TerminalSplitView {
  let state: TerminalSplitState?
  let resize: @MainActor ([Int], Double) -> Void
  let updatePane: (NativeView, TerminalPaneKey, NativeViewContext) -> Void
  let pane: (TerminalPaneKey, NativeViewContext) -> NativeView

  /// Creates terminal panes with retained content and a live update callback.
  public init(
    state: TerminalSplitState?, resize: @escaping @MainActor ([Int], Double) -> Void,
    updatePane: @escaping (NativeView, TerminalPaneKey, NativeViewContext) -> Void = { _, _, _ in },
    pane: @escaping (TerminalPaneKey, NativeViewContext) -> NativeView
  ) {
    self.state = state
    self.resize = resize
    self.updatePane = updatePane
    self.pane = pane
  }

  /// Creates panes whose terminal views manage their own updates.
  public init(
    state: TerminalSplitState?, resize: @escaping @MainActor ([Int], Double) -> Void,
    pane: @escaping (TerminalPaneKey) -> NativeView
  ) {
    self.init(state: state, resize: resize) { key, _ in pane(key) }
  }

  /// Builds the pane region and its native divider controls.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = TerminalSplitSurface()
    view.show(self, in: context)
    return view
  }

  /// Adds and removes panes while retaining existing terminal views.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? TerminalSplitSurface)?.show(self, in: context)
  }

  static func identifier(_ key: TerminalPaneKey) -> String {
    switch key {
    case .agent: "terminal-pane-agent"
    case .shell(let id): "terminal-pane-\(id)"
    }
  }
}

private final class TerminalSplitSurface: NativeLayoutView {
  private let dividers = WorkspaceDividerLayer()
  private let content = TerminalPaneContainer()
  private var model: TerminalSplitView?
  private var context = NativeViewContext()
  private var panes: [TerminalPaneKey: TerminalPaneSlot] = [:]
  private var preview: TerminalSplitLayout?

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(content)
    addSubview(dividers)
  }

  func show(_ next: TerminalSplitView, in context: NativeViewContext) {
    if model?.state != next.state { preview = nil }
    model = next
    self.context = context
    let layout = next.state?.layout ?? .pane(.agent)
    let keys = layout.keys
    for (key, slot) in panes where !keys.contains(key) {
      slot.removeFromSuperview()
      panes.removeValue(forKey: key)
    }
    for key in keys {
      let slot = panes[key] ?? TerminalPaneSlot()
      var environment = context
      environment.presentationAnchor = slot
      if let view = slot.terminal {
        next.updatePane(view, key, environment)
      } else {
        panes[key] = slot
        content.addSubview(slot)
        slot.identify(TerminalSplitView.identifier(key))
        slot.mount(next.pane(key, environment))
      }
      slot.showFocus(key == (next.state?.focused ?? .agent), dark: context.isDark)
    }
    updateDividers()
    requestLayout()
  }

  private func updateDividers() {
    let controls = model?.state.map { state in
      WorkspacePaneDividers(
        layout: .terminal(preview ?? state.layout), source: .terminal(state.layout),
        drag: { [weak self] path, ratio in
          self?.setPreview(state.layout.resizing(at: path, to: ratio))
        },
        commit: { [weak self] path, ratio in
          self?.setPreview(nil)
          self?.model?.resize(path, ratio)
        })
    }
    dividers.show(controls, in: context) { [weak self] in self?.setPreview(nil) }
  }

  private func setPreview(_ layout: TerminalSplitLayout?) {
    guard preview != layout else { return }
    preview = layout
    updateDividers()
    requestLayout()
  }

  override func arrange(in rect: CGRect) {
    content.place(in: rect)
    dividers.place(in: rect)
    let layout = preview ?? model?.state?.layout ?? .pane(.agent)
    for pane in layout.geometry(in: content.bounds).panes {
      panes[pane.key]?.place(in: pane.frame)
    }
  }
}

private final class TerminalPaneContainer: NativeLayoutView {
  override func arrange(in rect: CGRect) {}
}

private final class TerminalPaneSlot: NativeLayoutView {
  private(set) var terminal: NativeView?
  private let dimmer = TerminalPaneShade()

  func mount(_ view: NativeView) {
    terminal = view
    clipsToBounds = true
    addSubview(view)
    addSubview(dimmer)
  }

  func showFocus(_ focused: Bool, dark: Bool) {
    dimmer.isHidden = focused
    #if os(macOS)
      dimmer.wantsLayer = true
      dimmer.layer?.backgroundColor = NSColor(white: dark ? 0.04 : 1, alpha: 0.35).cgColor
    #else
      dimmer.backgroundColor = UIColor(white: dark ? 0.04 : 1, alpha: 0.35)
      dimmer.isUserInteractionEnabled = false
    #endif
  }
}

private final class TerminalPaneShade: NativeView {
  #if os(macOS)
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  #endif
}
