import Foundation
public import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Palette presentation actions for the focused window or iPad scene.
public struct PaletteCommandActions {
  /// Open the command palette.
  public var openPalette: @MainActor () -> Void
  /// Open grouped keyboard help.
  public var openShortcuts: @MainActor () -> Void
  /// Open the palette scoped to sessions, searching by name (Option-Command-S).
  public var findSession: @MainActor () -> Void

  /// Creates scene-local presentation actions.
  public init(
    openPalette: @escaping @MainActor () -> Void, openShortcuts: @escaping @MainActor () -> Void,
    findSession: @escaping @MainActor () -> Void
  ) {
    self.openPalette = openPalette
    self.openShortcuts = openShortcuts
    self.findSession = findSession
  }
}

extension NativeViewContext {
  /// The focused scene's palette and shortcut help.
  public var paletteCommands: PaletteCommandActions? {
    get { self[PaletteCommandsOption.self] }
    set { self[PaletteCommandsOption.self] = newValue }
  }

  private enum PaletteCommandsOption: NativeContextKey {
    static let defaultValue: PaletteCommandActions? = nil
  }
}

/// Opens the window's command palette (the sidebar's Search). It holds no closure, so it stays
/// equal across updates.
public struct OpenCommandPaletteAction: Equatable {
  let presenter: PalettePresenter

  /// Opens the palette.
  @MainActor public func callAsFunction() { presenter.open?("") }

  /// Opens session search with a query from the sidebar.
  @MainActor public func searchSessions(_ query: String) {
    presenter.open?(query)
  }

  /// Equal for the same window's presenter.
  public static func == (lhs: Self, rhs: Self) -> Bool { lhs.presenter === rhs.presenter }
}

/// Presents a window's palette; the window refreshes ``open`` on each update.
@MainActor
final class PalettePresenter {
  var open: (@MainActor (String) -> Void)?
}

extension NativeViewContext {
  /// Opens the command palette; `nil` outside a window with one.
  public var openCommandPalette: OpenCommandPaletteAction? {
    get { self[OpenCommandPaletteOption.self] }
    set { self[OpenCommandPaletteOption.self] = newValue }
  }

  private enum OpenCommandPaletteOption: NativeContextKey {
    static let defaultValue: OpenCommandPaletteAction? = nil
  }
}

/// Owns the palette and guide for one window. Commands are captured before presenting the sheet.
@MainActor
public final class PalettePresentation {
  private let pageCommands = PagePaletteSources()
  private let presenter = PalettePresenter()
  private var capturedCommands = SessionCommandActions()
  private var pendingTarget: PaletteTarget?
  private var sheet: NativeSheet?
  private var context = NativeViewContext()
  private var state: (@MainActor () -> PaletteViewState)?
  private var actions: PaletteActions?
  private var initiallyPresented = false
  private var recentSwitch: RecentSessionsAction? { context.paletteRecentSessions }
  #if DEBUG
    private lazy var hooks = PerformanceHooks(["palette", "palette.close"]) { [weak self] hook in
      if hook == "palette" { self?.open(.all) } else { self?.sheet?.dismiss() }
    }
  #endif

  /// Creates a palette presenter ready to receive the window's commands.
  public init() {}

  /// Captures actions from the focused pane when opening the palette.
  public func updateWorkspace(_ workspace: NativeViewContext?) {
    context.sessionCommands = workspace?.sessionCommands
  }

  /// Supplies native commands to the window. The session list is collected only when needed.
  public func update(
    context: inout NativeViewContext, state: @escaping @MainActor () -> PaletteViewState,
    actions: PaletteActions, initiallyPresented: Bool = false
  ) {
    self.state = state
    self.actions = actions
    presenter.open = { [weak self] in self?.open(.all, query: $0) }
    context.openCommandPalette = OpenCommandPaletteAction(presenter: presenter)
    context.pagePaletteSources = pageCommands
    context.paletteCommands = PaletteCommandActions(
      openPalette: { [weak self] in self?.open(.all) },
      openShortcuts: { [weak self] in self?.help() },
      findSession: { [weak self] in self?.open(.sessions) })
    context.paletteToggleSidebar = { [weak self] in self?.actions?.perform(.toggleSidebar) }
    self.context = context
    #if DEBUG
      installHooks(on: context.presentationAnchor)
    #endif
    if initiallyPresented && !self.initiallyPresented {
      Task { @MainActor [weak self] in
        if self?.initiallyPresented == true { self?.open(.all) }
      }
    }
    self.initiallyPresented = initiallyPresented
  }

  #if DEBUG
    private func installHooks(on view: NativeView?) {
      #if os(macOS)
        let previous = unsafe hooks.superview
      #else
        let previous = hooks.superview
      #endif
      guard previous !== view else { return }
      hooks.removeFromSuperview()
      view?.addSubview(hooks)
    }
  #endif

  private func help() {
    guard let state = state?() else { return }
    KeyboardShortcutsSheet(
      nestedAgents: state.offersNestedAgents, terminalSplit: state.offersTerminalSplit,
      quickPick: state.quickPickAvailable && state.usesFuzzySearch
    ).present(in: context)
  }

  private func recentEntry(_ state: PaletteViewState) -> [PaletteEntry] {
    guard state.quickPickAvailable, state.usesFuzzySearch, recentSwitch?.canChoose() == true else {
      return []
    }
    return [
      PaletteEntry(
        id: "switch-to-recent", title: "Switch to recent session",
        symbol: "clock.arrow.circlepath", shortcut: "⌃]",
        keywords: ["previous", "visited", "switcher"],
        target: .recentSessions(holdingDirection: nil))
    ]
  }

  private func open(_ scope: PaletteScope, query: String = "") {
    guard sheet == nil, let state = state?(), let actions else { return }
    capturedCommands = context.sessionCommands ?? SessionCommandActions()
    if recentSwitch?.canStepSidebar() == true,
      let step = recentSwitch?.stepSidebar
    {
      if capturedCommands.previousSession == nil { capturedCommands.previousSession = { step(-1) } }
      if capturedCommands.nextSession == nil { capturedCommands.nextSession = { step(1) } }
    }
    sheet = context.presentSheet(
      "Command Palette", size: CGSize(width: 620, height: 480),
      onDismiss: { [weak self] in
        self?.sheet = nil
        self?.executePending()
      },
      content: { environment in
        let choices: (@MainActor (String) -> [PaletteEntry])?
        if state.quickPickAvailable, state.usesFuzzySearch,
          pageCommands.visible.contains(where: { $0.sessionActions != nil })
        {
          choices = { [pageCommands] id in pageCommands.sessionEntries(id, state: state) }
        } else {
          choices = nil
        }
        return CommandPalette(
          state: state,
          commands: PaletteCatalog.entries(state: state, commands: capturedCommands)
            + pageCommands.entries(for: state) + recentEntry(state),
          findsSessions: scope == .sessions, initialQuery: query, search: actions.search,
          recent: actions.recent, sessionActions: choices, context: environment
        ) { [weak self] target in
          self?.pendingTarget = target
          environment.dismiss()
        }
      })
  }

  private func executePending() {
    defer { capturedCommands = SessionCommandActions() }
    guard let target = pendingTarget, let state, let actions else { return }
    pendingTarget = nil
    switch target {
    case .recentSessions(let direction): recentSwitch?.open(holdingDirection: direction)
    case .sessionCommand(let source, let session, let id):
      pageCommands.perform(source: source, id: id, state: state(), session: session)
    case .pageCommand(let source, let id):
      pageCommands.perform(source: source, id: id, state: state())
    case .focusedCommand(let id): FocusedPaletteCommand.perform(id, in: capturedCommands)
    case .composer: capturedCommands.focusComposer?()
    case .toggleTerminal: capturedCommands.toggleViewMode?()
    case .changes: capturedCommands.openChanges?()
    case .toggleInspector: capturedCommands.toggleInspector?()
    default: actions.perform(target)
    }
  }
}
