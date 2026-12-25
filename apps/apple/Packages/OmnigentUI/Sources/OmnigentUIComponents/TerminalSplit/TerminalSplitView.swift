public import Foundation
public import Observation
public import OmnigentPlatform
import os

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Persisted per-session split Terminal state shared by the toolbar and terminal view.
@Observable
public final class TerminalSplitPanes {
  /// Owning session identifier.
  public let sessionID: String
  /// Current split state, or `nil` when unsplit.
  public private(set) var state: TerminalSplitState?
  /// Shell pane awaiting close confirmation.
  public var closingShell: String?

  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private var seenShells: Set<String> = []
  static let keyPrefix = "omnigent:terminal-split:"
  private static let logger = Logger(subsystem: "ai.omnigent.app", category: "terminal-split")

  /// Restores the saved split state for `sessionID`.
  public init(sessionID: String, defaults: UserDefaults = .standard) {
    self.sessionID = sessionID
    self.defaults = defaults
    state = Self.restore(defaults.data(forKey: Self.keyPrefix + sessionID))
  }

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

  /// Splits the focused pane with `shellID` along `axis`.
  public func split(with shellID: String, axis: TerminalSplitAxis) {
    update(TerminalSplitState.splitting(state, with: shellID, axis: axis))
  }

  /// Removes `key`'s pane.
  public func remove(_ key: TerminalPaneKey) { update(state?.removing(key)) }

  /// Resizes the split at `path`.
  public func resize(at path: [Int], to ratio: Double) {
    update(state?.resizing(at: path, to: ratio))
  }

  /// Focuses `key`'s pane.
  public func focus(_ key: TerminalPaneKey) { update(state?.focusing(key)) }

  /// Cycles focus by `step` panes in reading order.
  public func cycle(by step: Int) { update(state?.cycling(by: step)) }

  /// Reconciles shell panes against the session's live terminal list.
  public func follow(listedTerminalIDs: Set<String>) {
    if listedTerminalIDs.isEmpty {
      seenShells = []
      return
    }
    let seen = seenShells
    update(state?.reconciled(liveShellIDs: listedTerminalIDs) { seen.contains($0) })
    seenShells.formUnion(listedTerminalIDs)
  }

  /// Drops shell panes absent from an authoritative list of `terminalIDs`.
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
      Self.logger.error(
        "Could not save a terminal split: \(String(describing: error), privacy: .public)")
    }
  }
}

/// Process-wide registry mapping session IDs to their ``TerminalSplitPanes``.
public final class TerminalSplitRegistry {
  /// Shared registry instance.
  public static let shared = TerminalSplitRegistry()
  private var panes: [String: TerminalSplitPanes] = [:]
  /// Backing defaults store for persisted splits.
  public let defaults: UserDefaults

  /// Creates a registry backed by `defaults`.
  public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

  /// Returns or creates the split state for `sessionID`.
  public func panes(of sessionID: String) -> TerminalSplitPanes {
    if let existing = panes[sessionID] { return existing }
    let created = TerminalSplitPanes(sessionID: sessionID, defaults: defaults)
    panes[sessionID] = created
    return created
  }
}

/// Actions and state exposed by a session's split Terminal toolbar and menus.
public struct TerminalSplitControls {
  /// The session's split state.
  public let panes: TerminalSplitPanes
  /// Available shell names, default first.
  public var shells: [String]
  /// Whether a shell operation is in progress.
  public var isBusy: Bool
  /// Splits the focused pane with the given axis and shell.
  public var split: @MainActor (TerminalSplitAxis, String) -> Void
  /// Closes the specified shell pane.
  public var close: @MainActor (TerminalPaneKey) -> Void

  /// Creates split terminal controls.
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

  /// Registers split terminal items on `actions` while the terminal is shown.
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

struct TerminalSplitToolbarItems {
  let controls: TerminalSplitControls
  static let width = 3

  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(.horizontal, spacing: 4, alignment: .center)
    stack.append(menu("Split Right", symbol: "rectangle.split.2x1", axis: .columns, in: context))
    stack.append(menu("Split Down", symbol: "rectangle.split.1x2", axis: .rows, in: context))
    if let focused = controls.panes.state?.focused, focused != .agent {
      let close = ContentAction(
        "Close Pane", symbol: "xmark.rectangle", iconOnly: true, in: context
      ) { controls.close(focused) }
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

/// Renders a session's single or split terminal panes with interactive dividers.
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
    let view = TerminalSplitSurface(frame: .zero)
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
  private let dividers = WorkspaceDividerLayer(frame: .zero)
  private let content = TerminalPaneContainer(frame: .zero)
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
      let slot = panes[key] ?? TerminalPaneSlot(frame: .zero)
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
  private let dimmer = NativeLayoutView(frame: .zero)

  func mount(_ view: NativeView) {
    terminal = view
    clipsToBounds = true
    dimmer.hitTestBehavior = .ignoreAll
    addSubview(view)
    addSubview(dimmer)
  }

  func showFocus(_ focused: Bool, dark: Bool) {
    dimmer.isHidden = focused
    dimmer.setSurface(background: NativeColor(white: dark ? 0.04 : 1, alpha: 0.35))
  }
}
