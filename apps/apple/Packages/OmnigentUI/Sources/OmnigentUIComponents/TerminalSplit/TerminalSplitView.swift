public import CoreGraphics
public import Foundation
public import Observation
public import OmnigentPlatform
import os

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// A recursive workspace layout keyed by the content of each pane.
nonisolated public indirect enum PaneLayout<Key: Hashable & Codable & Sendable>: Hashable, Codable,
  Sendable
{
  /// One pane.
  case pane(Key)
  /// Two subtrees split by `ratio`.
  case split(axis: TerminalSplitAxis, ratio: Double, first: Self, second: Self)
  /// Minimum ratio for either side of a split.
  public static var minimumRatio: Double { 0.25 }
  /// Maximum ratio for either side of a split.
  public static var maximumRatio: Double { 0.75 }
  /// Clamps `ratio` into the allowed range, defaulting non-finite values to `0.5`.
  public static func clamped(_ ratio: Double) -> Double {
    ratio.isFinite ? min(maximumRatio, max(minimumRatio, ratio)) : 0.5
  }
  /// Panes in reading order.
  public var keys: [Key] {
    switch self {
    case .pane(let key): [key]
    case .split(_, _, let first, let second): first.keys + second.keys
    }
  }
  /// 1-based position labels when split, or empty for a single pane.
  public var paneNumbers: [Key: Int] {
    guard case .split = self else { return [:] }
    return Dictionary(uniqueKeysWithValues: keys.enumerated().map { ($0.element, $0.offset + 1) })
  }
  /// Splits `target` in two with `newKey` along `axis`.
  public func splitting(
    _ target: Key, with newKey: Key, axis: TerminalSplitAxis, before: Bool = false
  ) -> Self {
    switch self {
    case .pane(let key):
      guard key == target else { return self }
      let added = Self.pane(newKey)
      return .split(
        axis: axis, ratio: 0.5, first: before ? added : self, second: before ? self : added)
    case .split(let splitAxis, let ratio, let first, let second):
      return .split(
        axis: splitAxis, ratio: ratio,
        first: first.splitting(target, with: newKey, axis: axis, before: before),
        second: second.splitting(target, with: newKey, axis: axis, before: before))
    }
  }
  /// Replaces a pane's content while preserving dividers.
  public func replacing(_ old: Key, with new: Key) -> Self {
    switch self {
    case .pane(let key): .pane(key == old ? new : key)
    case .split(let axis, let ratio, let first, let second):
      .split(
        axis: axis, ratio: ratio, first: first.replacing(old, with: new),
        second: second.replacing(old, with: new))
    }
  }
  /// Swaps two panes without moving dividers.
  public func swapping(_ leading: Key, _ trailing: Key) -> Self {
    switch self {
    case .pane(let key): .pane(key == leading ? trailing : (key == trailing ? leading : key))
    case .split(let axis, let ratio, let first, let second):
      .split(
        axis: axis, ratio: ratio, first: first.swapping(leading, trailing),
        second: second.swapping(leading, trailing))
    }
  }
  /// Drops `key`'s pane so its sibling takes the freed space.
  public func removing(_ key: Key) -> Self? {
    switch self {
    case .pane(let pane): return pane == key ? nil : self
    case .split(let axis, let ratio, let first, let second):
      let (keptFirst, keptSecond) = (first.removing(key), second.removing(key))
      guard let keptFirst else { return keptSecond }
      guard let keptSecond else { return keptFirst }
      return .split(axis: axis, ratio: ratio, first: keptFirst, second: keptSecond)
    }
  }
  /// Sets the clamped ratio of the split at `path`.
  public func resizing(at path: [Int], to ratio: Double) -> Self {
    guard case .split(let axis, let current, let first, let second) = self else { return self }
    guard let index = path.first else {
      return .split(axis: axis, ratio: Self.clamped(ratio), first: first, second: second)
    }
    let rest = Array(path.dropFirst())
    return .split(
      axis: axis, ratio: current,
      first: index == 0 ? first.resizing(at: rest, to: ratio) : first,
      second: index == 1 ? second.resizing(at: rest, to: ratio) : second)
  }
  /// Whether every split ratio is in range and all pane keys are unique.
  public var isValid: Bool {
    let keys = keys
    return Set(keys).count == keys.count && ratiosInRange
  }
  private var ratiosInRange: Bool {
    switch self {
    case .pane: true
    case .split(_, let ratio, let first, let second):
      ratio >= Self.minimumRatio && ratio <= Self.maximumRatio && first.ratiosInRange
        && second.ratiosInRange
    }
  }
  func pane(at point: CGPoint, in area: CGRect) -> PaneGeometry<Key>.Pane? {
    guard area.contains(point) else { return nil }
    switch self {
    case .pane(let key): return .init(key: key, frame: area)
    case .split(let axis, let ratio, let first, let second):
      let (firstArea, secondArea) = Self.childAreas(in: area, axis: axis, ratio: ratio)
      return firstArea.contains(point)
        ? first.pane(at: point, in: firstArea) : second.pane(at: point, in: secondArea)
    }
  }
  private static func childAreas(in area: CGRect, axis: TerminalSplitAxis, ratio: Double)
    -> (CGRect, CGRect)
  {
    axis == .columns
      ? area.divided(atDistance: area.width * ratio, from: .minXEdge)
      : area.divided(atDistance: area.height * ratio, from: .minYEdge)
  }
  /// Computes pane and divider rectangles within `area`.
  public func geometry(in area: CGRect) -> PaneGeometry<Key> {
    var geometry = PaneGeometry<Key>()
    place(in: area, path: [], into: &geometry)
    return geometry
  }
  private func place(in area: CGRect, path: [Int], into geometry: inout PaneGeometry<Key>) {
    switch self {
    case .pane(let key): geometry.panes.append(.init(key: key, frame: area))
    case .split(let axis, let ratio, let first, let second):
      let (firstArea, secondArea) = Self.childAreas(in: area, axis: axis, ratio: ratio)
      geometry.dividers.append(PaneDivider(path: path, axis: axis, ratio: ratio, area: area))
      first.place(in: firstArea, path: path + [0], into: &geometry)
      second.place(in: secondArea, path: path + [1], into: &geometry)
    }
  }
}
/// Resolved pane and divider rectangles for a split tree.
nonisolated public struct PaneGeometry<Key: Hashable & Sendable>: Hashable, Sendable {
  /// One pane's rectangle.
  public struct Pane: Hashable, Sendable {
    /// The pane key.
    public var key: Key
    /// The pane frame.
    public var frame: CGRect
  }
  /// Panes in reading order.
  public var panes: [Pane] = []
  /// Dividers, outermost first.
  public var dividers: [PaneDivider] = []
}
/// Interactive boundary dividing two split subtrees.
nonisolated public struct PaneDivider: Hashable, Sendable {
  /// Child indexes from the root to the split.
  public var path: [Int]
  /// Split orientation.
  public var axis: TerminalSplitAxis
  /// Current split ratio.
  public var ratio: Double
  /// Divided container rectangle.
  public var area: CGRect
  /// Coordinate of the divider line along its axis.
  public var offset: CGFloat {
    axis == .columns ? area.minX + area.width * ratio : area.minY + area.height * ratio
  }
  /// Computes the clamped ratio requested by `location`.
  public func ratio(at location: CGPoint) -> Double {
    let span = axis == .columns ? area.width : area.height
    guard span > 0 else { return ratio }
    return TerminalSplitLayout.clamped(
      (axis == .columns ? location.x - area.minX : location.y - area.minY) / span)
  }
}
/// Orientation of a split container.
nonisolated public enum TerminalSplitAxis: String, Hashable, Codable, Sendable {
  /// Side-by-side columns.
  case columns
  /// Top-to-bottom rows.
  case rows
}
/// Identifies a pane inside a split Terminal view.
nonisolated public enum TerminalPaneKey: Hashable, Codable, Sendable {
  /// The session's agent terminal pane.
  case agent
  /// A shell pane keyed by terminal ID.
  case shell(String)
  /// Shell terminal ID, or `nil` for the agent pane.
  public var shellID: String? { if case .shell(let id) = self { id } else { nil } }
}
/// Split geometry specialized for terminal panes.
public typealias TerminalSplitLayout = PaneLayout<TerminalPaneKey>
/// A session's split Terminal tree and currently focused pane.
nonisolated public struct TerminalSplitState: Hashable, Codable, Sendable {
  /// Active split tree.
  public private(set) var layout: TerminalSplitLayout
  /// Currently focused pane key.
  public private(set) var focused: TerminalPaneKey
  /// Creates a validated split state, or `nil` if unsplit or invalid.
  public init?(layout: TerminalSplitLayout, focused: TerminalPaneKey) {
    guard case .split = layout, layout.isValid, layout.keys.contains(focused) else { return nil }
    (self.layout, self.focused) = (layout, focused)
  }
  /// Splits the focused pane with `shellID` along `axis` and focuses the new shell.
  public static func splitting(
    _ state: Self?, with shellID: String, axis: TerminalSplitAxis
  ) -> Self? {
    let (layout, newKey) = (state?.layout ?? .pane(.agent), TerminalPaneKey.shell(shellID))
    guard !layout.keys.contains(newKey) else { return state }
    return Self(
      layout: layout.splitting(state?.focused ?? .agent, with: newKey, axis: axis), focused: newKey)
  }
  /// Removes `key`'s pane, returning `nil` when only one pane remains.
  public func removing(_ key: TerminalPaneKey) -> Self? {
    guard let layout = layout.removing(key) else { return nil }
    let keys = layout.keys
    return Self(layout: layout, focused: keys.contains(focused) ? focused : keys[0])
  }
  /// Returns a copy with the split at `path` resized to `ratio`.
  public func resizing(at path: [Int], to ratio: Double) -> Self {
    var resized = self
    resized.layout = layout.resizing(at: path, to: ratio)
    return resized
  }
  /// Returns a copy with `key` focused if present.
  public func focusing(_ key: TerminalPaneKey) -> Self {
    guard layout.keys.contains(key) else { return self }
    var focusedState = self
    focusedState.focused = key
    return focusedState
  }
  /// Cycles focus forward (`1`) or backward (`-1`) in reading order.
  public func cycling(by step: Int) -> Self {
    let keys = layout.keys
    let index = keys.firstIndex(of: focused) ?? 0
    return focusing(keys[((index + step) % keys.count + keys.count) % keys.count])
  }
  /// Drops shell panes reported gone, returning `nil` when unsplit.
  public func reconciled(liveShellIDs: Set<String>, isGone: (String) -> Bool) -> Self? {
    var state: Self? = self
    for case .shell(let id) in layout.keys where !liveShellIDs.contains(id) && isGone(id) {
      state = state?.removing(.shell(id))
    }
    return state
  }
}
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
    (self.sessionID, self.defaults) = (sessionID, defaults)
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
    (self.panes, self.shells, self.isBusy) = (panes, shells, isBusy)
    (self.split, self.close) = (split, close)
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
    if state.focused != .agent { actions.closeTerminalPane = { close(state.focused) } }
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
  ) { (self.state, self.resize, self.updatePane, self.pane) = (state, resize, updatePane, pane) }
  /// Creates panes whose terminal views manage their own updates.
  public init(
    state: TerminalSplitState?, resize: @escaping @MainActor ([Int], Double) -> Void,
    pane: @escaping (TerminalPaneKey) -> NativeView
  ) { self.init(state: state, resize: resize) { key, _ in pane(key) } }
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
    (model, self.context) = (next, context)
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
    for pane in layout.geometry(in: content.bounds).panes { panes[pane.key]?.place(in: pane.frame) }
  }
}
private final class TerminalPaneContainer: NativeLayoutView {
  override func arrange(in rect: CGRect) {}
}
private final class TerminalPaneSlot: NativeLayoutView {
  private(set) var terminal: NativeView?
  private let dimmer = NativeLayoutView(frame: .zero)
  func mount(_ view: NativeView) {
    (terminal, clipsToBounds, dimmer.hitTestBehavior) = (view, true, .ignoreAll)
    addSubview(view)
    addSubview(dimmer)
  }
  func showFocus(_ focused: Bool, dark: Bool) {
    dimmer.isHidden = focused
    dimmer.setSurface(background: NativeColor(white: dark ? 0.04 : 1, alpha: 0.35))
  }
}
