import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentTerminalStores
import OmnigentTerminalUI
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The harness TUI when the core reports it ready, else the package's placeholder. Where the
/// owner split the Terminal view, the shells they split off show beside it, and keep showing
/// while the agent's terminal is down, as the web's.
struct ConversationHarnessTerminal: PageContent {
  let surface: TerminalSurfaceController?
  let harness: String?
  /// Why the surface couldn't start.
  let error: GhosttyError?
  /// The session's terminals, for the split's shell panes.
  var terminals: TerminalStore?
  /// The session's split; `nil` shows the agent's pane alone.
  var split: TerminalSplitPanes?
  /// Attaches a shell pane's terminal.
  var attachShell: @MainActor (String) -> TerminalSurfaceController? = { _ in nil }
  /// Shows a failure.
  var report: @MainActor (String) -> Void = { _ in }

  var opener: TerminalLinkOpener?

  func makeView(in context: NativeViewContext) -> NativeView {
    let host = HarnessTerminalHost(frame: .zero)
    update(host, in: context)
    return host
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? HarnessTerminalHost)?.apply(self, in: context)
  }

  fileprivate var closePrompt: ShellClosePrompt {
    ShellClosePrompt(
      pending: NativeValue(get: { split?.closingShell }, set: { split?.closingShell = $0 }),
      targets: { id in
        guard let terminals else { return [nil] }
        let name = terminals.terminals.rows.first { $0.terminal.id == id }?.terminal.displayLabel
        return [ShellCloseTarget(store: terminals, terminalID: id, name: name)]
      }, close: closeShell)
  }

  private func closeShell(_ id: String) {
    guard let store = terminals?.terminals else { return }
    split?.closingShell = nil
    Task {
      // The pane goes once the shell leaves the session's list.
      await store.delete(id)
      if let error = store.lastError {
        report("The shell could not be closed: \(error.message)")
      }
    }
  }
}

private final class HarnessTerminalHost: NativeSlot {
  private let changes = NativeObservation()
  private let prompt = ConversationRead<String>()
  private let pruning = ConversationRead<String>()
  private var splitView: NativeView?
  private var focusedPane: TerminalPaneKey?
  private var focusTask: Task<Void, Never>?
  private var input: ConversationHarnessTerminal?
  private var context = NativeViewContext()

  override init(frame: CGRect) {
    super.init(frame: frame)
    attachmentDidChange = { [weak self] attached in
      guard let self else { return }
      if attached, let input {
        apply(input, in: context)
      } else {
        changes.cancel()
        prompt.stop()
        pruning.stop()
        focusTask?.cancel()
      }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func apply(_ input: ConversationHarnessTerminal, in context: NativeViewContext) {
    self.input = input
    self.context = context
    let split = input.split
    changes.start {
      (split?.state, input.terminals?.terminals.rows.map(\.terminal.id), split?.closingShell)
    } deliver: { [weak self] snapshot in
      guard let self else { return }
      if let ids = snapshot.1 { split?.follow(listedTerminalIDs: Set(ids)) }
      if contentIsAttached {
        prompt.update(snapshot.2) { _ in await input.closePrompt.present(in: context) }
        let shells = snapshot.0?.layout.keys.compactMap(\.shellID) ?? []
        pruning.update(shells.isEmpty ? nil : split?.sessionID) { _ in
          guard let store = input.terminals?.terminals,
            case .success(let listed) = await store.list(), !Task.isCancelled
          else { return }
          split?.prune(keeping: Set(listed.map(\.id)))
        }
      }
      guard input.surface != nil || snapshot.0 != nil else {
        showPlaceholder(input, in: context)
        return
      }
      let selected = snapshot.0?.focused ?? .agent
      let layout = TerminalSplitView(
        state: snapshot.0,
        resize: { split?.resize(at: $0, to: $1) },
        updatePane: { view, key, values in
          (view as? HarnessPane)?.update(key, input: input, selected: selected, in: values)
        },
        pane: { key, values in
          let view = HarnessPane(frame: .zero)
          view.update(key, input: input, selected: selected, in: values)
          return view
        })
      if let splitView {
        layout.update(splitView, in: context)
      } else {
        splitView = layout.makeView(in: context)
        content = splitView
      }
      if let focusedPane, focusedPane != selected { focus(selected) }
      focusedPane = selected
    }
  }

  private func showPlaceholder(_ input: ConversationHarnessTerminal, in context: NativeViewContext)
  {
    splitView = nil
    focusedPane = nil
    let body = NativeStack()
    body.append(TerminalPlaceholderView(harness: input.harness).makeView(in: context), share: 1)
    if let error = input.error {
      body.append(
        contentCaption(
          String(describing: error), symbol: "exclamationmark.triangle",
          in: context, color: .systemRed))
    }
    content = body
  }

  private func focus(_ key: TerminalPaneKey) {
    focusTask?.cancel()
    focusTask = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
      guard let self, contentIsAttached, context.isActiveTabPane, !context.isTabContentHidden,
        let input
      else { return }
      let controller = key.shellID.flatMap { input.terminals?.controllers[$0] } ?? input.surface
      if controller?.hasKeyboardFocus == false { controller?.focus() }
    }
  }
}

private final class HarnessPane: NativeSlot {
  private let focus = NativeObservation()
  private weak var controller: TerminalSurfaceController?

  func update(
    _ key: TerminalPaneKey, input: ConversationHarnessTerminal,
    selected: TerminalPaneKey, in context: NativeViewContext
  ) {
    let next: TerminalSurfaceController?
    switch key {
    case .agent: next = input.surface
    case .shell(let id): next = controller ?? input.attachShell(id)
    }
    if next !== controller || content == nil {
      controller = next
      focus.cancel()
      if let next {
        content = SessionTerminalView(controller: next, opener: input.opener)
        var initial = true
        focus.bind {
          next.hasKeyboardFocus
        } update: { [weak split = input.split] hasFocus in
          if !initial, hasFocus { split?.focus(key) }
          initial = false
        }
      } else {
        let label = contentCaption("Terminal Unavailable", symbol: "apple.terminal", in: context)
        if key == .agent { label.identify("terminal-split-agent-unavailable") }
        content = label
      }
    }
    guard let terminal = content as? SessionTerminalView else { return }
    terminal.openTerminalURL = input.opener
    terminal.isEnabled = context.isEnabled
    terminal.updateFocus(
      isShown: !context.isTabContentHidden, isActive: context.isActiveTabPane && key == selected)
  }
}
