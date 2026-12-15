public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The Fork dialog: "Clone session", "Fork from this response" or "Continue in another
/// directory", with the agent, host (or a new sandbox), directory, model, effort and
/// permissions, and under Advanced the title and a worktree branch. The buttons repeat the
/// title's verb: Clone and Clone & start, Fork and Fork & start, or Continue.
public struct ForkSheet {
  fileprivate let state: ForkViewState
  fileprivate let actions: ForkActions

  /// Creates the dialog.
  /// - Parameters:
  ///   - state: Choices.
  ///   - actions: Fork and cancel.
  public init(state: ForkViewState, actions: ForkActions) {
    self.state = state
    self.actions = actions
  }

  /// Builds the form for cloning, forking or continuing the session.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = ForkSheetContent(self, in: context)
    return view
  }

  /// Refreshes the choices and validation messages in the displayed form.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? ForkSheetContent)?.show(self, in: context)
  }
}

private final class ForkSheetContent: NativeLayoutView {
  private var state: ForkViewState
  private var actions: ForkActions
  private var context: NativeViewContext
  @NativeValue private var choices: ForkChoices
  private let sheet = InspectorFormSheet(frame: .zero)
  private let setup = NativeSlot()
  private let directory = NativeSlot()
  private let field: ContentField
  private let recent = NativeSlot()
  private let browse = NativeSlot()
  private let options: ForkOptionsContent
  private let messages = NativeSlot()
  private let selection = NativeObservation()
  private let validation = NativeObservation()
  private var selectedHost: String?
  private var selectedAgent: String?
  private var browser: NativeSheet?
  private var reported = false

  init(_ input: ForkSheet, in context: NativeViewContext) {
    state = input.state
    actions = input.actions
    self.context = context
    let binding = NativeValue<ForkChoices>.local(Self.initial(input.state))
    _choices = binding
    field = ContentField("Directory", text: binding.directory, in: context)
    options = ForkOptionsContent(choices: binding, in: context)
    super.init(frame: .zero)
    identify("fork-sheet")
    field.field.identify("fork-directory")
    field.setFont(.monospacedSystemFont(ofSize: context.font(.body).pointSize, weight: .regular))
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    row.append(field, share: 1)
    row.append(recent)
    row.append(browse)
    directory.content = context.formSection(views: [
      ContentPair(contentLabel("Directory", font: context.font(.body)), row, minimumLeading: 90)
    ])
    for view in [setup, options, directory, messages] as [NativeView] { sheet.fields.append(view) }
    addSubview(sheet)
    attachmentDidChange = { [weak self] attached in
      guard let self else { return }
      if attached {
        self.reportSelection()
      } else if self.reported {
        self.reported = false
        self.actions.disappeared?()
      }
    }
    show(input, in: context)
    selection.bind {
      ChoiceSelection(binding.value)
    } update: { [weak self] _ in
      guard let self else { return }
      self.reportSelection()
      self.refresh()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private static func initial(_ state: ForkViewState) -> ForkChoices {
    ForkChoices(
      agentID: state.agentID, directory: state.directory, start: false,
      hostID: state.options.hosts.first?.id)
  }

  /// Only rebuild option rows when their available choices might change.
  private struct ChoiceSelection: Equatable {
    let agent: String
    let host: String?
    let sandbox: Bool
    let provider: String?
    let model: String?
    let approvalMode: String?

    init(_ choices: ForkChoices) {
      agent = choices.agentID
      host = choices.hostID
      sandbox = choices.isSandbox
      provider = choices.sandboxProvider
      model = choices.model
      approvalMode = choices.approvalMode
    }
  }

  func show(_ input: ForkSheet, in context: NativeViewContext) {
    let changed = state.id != input.state.id
    state = input.state
    actions = input.actions
    self.context = context
    if changed {
      browser?.dismiss()
      choices = Self.initial(state)
      reported = false
    } else if choices.hostID == nil, !choices.isSandbox, let first = state.options.hosts.first {
      choices.hostID = first.id
    }
    sheet.title(state.title, in: context)
    refresh()
  }

  private func reportSelection() {
    guard contentIsAttached else { return }
    guard !reported || choices.hostID != selectedHost || choices.agentID != selectedAgent else {
      return
    }
    if reported, state.kind == .anotherDirectory, selectedHost != nil,
      choices.hostID != selectedHost
    {
      choices.directory = ""
      choices.branch = ""
      browser?.dismiss()
    }
    selectedHost = choices.hostID
    selectedAgent = choices.agentID
    reported = true
    actions.selectionChanged?(choices.agentID, choices.hostID)
  }

  private func refresh() {
    var enabled = context
    enabled.presentationAnchor = self
    enabled.isEnabled = context.isEnabled && !state.isForking
    let form = context.formSection()
    if state.kind == .anotherDirectory {
      let message =
        "Choose an existing directory to continue this conversation in a new session, optionally in a new git worktree. Files from the missing workspace won’t be restored."
      form.append(
        contentLabel(message, font: enabled.font(.body)).named("fork-another-directory-description")
      )
    }
    form.append(
      enabled.formChoice(
        "Agent", selection: $choices.agentID,
        options: state.agents.map { ($0.id, $0.name) }, identifier: "fork-agent"))
    setup.content = form
    let input = ForkOptionsSections(
      options: state.options, actions: actions, startsOnHost: startsInDirectory,
      harness: state.agents.first { $0.id == choices.agentID }?.harness, choices: $choices)
    options.show(input, in: enabled)
    directory.isHidden = !startsInDirectory
    field.setEditable(enabled.isEnabled)
    if !directory.isHidden { directoryActions(in: enabled) }
    validation.bind { [weak self] in
      guard let self else { return nil as String? }
      return self.state.recoveryProblem(self.choices)
    } update: { [weak self] problem in
      self?.feedback(problem)
    }
  }

  private func feedback(_ problem: String?) {
    let list = NativeStack(spacing: Theme.Spacing.small)
    if let problem {
      list.append(
        contentLabel(problem, font: context.font(.callout), color: .secondaryText)
          .named("fork-recovery-problem"))
    }
    if let error = state.errorMessage {
      list.append(
        contentCaption(
          error, symbol: "exclamationmark.triangle.fill",
          in: context, color: Theme.failure.resolve(in: context)
        ).named("fork-error"))
    }
    if let reason = startUnavailableReason, state.kind != .anotherDirectory, !choices.isSandbox {
      list.append(
        context.formDetail("\(state.verb) copies the conversation without starting it. \(reason)")
          .named("fork-start-unavailable"))
    }
    messages.isHidden = list.subviews.isEmpty
    messages.content = list
    sheet.actions.content = bar(problem: problem)
  }

  private func bar(problem: String?) -> NativeView {
    let row = InspectorFormSheet.strip()
    row.append(
      InspectorFormSheet.action(
        "Cancel", id: "fork-cancel", cancel: true, in: context,
        perform: actions.cancel))
    row.appendSpace()
    if state.isForking { row.append(inspectorSpinner(compact: true)) }
    func commit(
      _ title: String, id: String, start: Bool, primary: Bool = true, reason: String? = nil
    ) {
      let button = InspectorFormSheet.action(
        title, id: id, primary: primary, in: context
      ) { [weak self] in
        guard let self else { return }
        var chosen = choices
        chosen.start = start
        actions.forkWith(chosen)
      }
      button.isEnabled = context.isEnabled && !state.isForking && reason == nil
      button.explain(reason)
      row.append(button)
    }
    if state.kind == .anotherDirectory {
      commit("Continue", id: "fork-continue", start: true, reason: problem)
    } else if !startsInDirectory {
      let reason =
        sandboxBlocked ? (state.options.sandboxProblem ?? "Checking current branches…") : nil
      commit(state.verb, id: "fork-clone", start: choices.isSandbox, reason: reason)
    } else {
      commit(state.verb, id: "fork-clone", start: false, primary: false)
      commit("\(state.verb) & start", id: "fork-clone-start", start: true)
    }
    return row
  }

  /// A new sandbox waits for the original's branches, and needs usable repositories and a
  /// profile where its provider requires one.
  private var sandboxBlocked: Bool {
    choices.isSandbox
      && (state.options.isCheckingBranches || state.options.sandboxProblem != nil)
  }

  /// Why the copy cannot start on the chosen host (or the source's, without a host list).
  private var startUnavailableReason: String? {
    guard !state.options.hosts.isEmpty else { return state.startUnavailableReason }
    return state.options.hosts.first { $0.id == choices.hostID }?.unavailableReason
      ?? (choices.hostID == nil ? state.startUnavailableReason : nil)
  }

  /// Continue always runs in the directory; a fork can when its start is available. A new
  /// sandbox has no directory.
  private var startsInDirectory: Bool {
    if choices.isSandbox { return false }
    if case .anotherDirectory = state.kind { return true }
    return startUnavailableReason == nil
  }

}

extension ForkSheetContent {
  private func directoryActions(in context: NativeViewContext) {
    recent.isHidden = state.recentDirectories.isEmpty
    if !recent.isHidden {
      recent.content = contentMenu(
        "Recent directories", symbol: "clock", in: context
      ) { [weak self] in
        guard let self else { return [] }
        return self.state.recentDirectories.map { path in
          .action(.init(title: path) { [weak self] in self?.choices.directory = path })
        }
      }.named("fork-recent-directories")
    }
    browse.isHidden = actions.browse == nil
    if let load = actions.browse {
      let button = ContentAction(
        "Browse Folders…", symbol: "folder", iconOnly: true,
        in: context
      ) { [weak self] in
        guard let self else { return }
        var anchor = context
        anchor.presentationAnchor = self
        let host = self.choices.hostID
        let path = self.choices.directory
        self.browser = anchor.presentSheet("Browse Folders", showsDone: false) { sheet in
          FolderBrowserView(
            initialPath: path.isEmpty ? nil : path, load: { await load(host, $0) },
            choose: { [weak self] path in
              self?.choices.directory = path
              sheet.dismiss()
            }, cancel: sheet.dismiss
          ).makeView(in: sheet)
        }
      }
      button.explain("Browse the host's folders")
      browse.content = button.named("fork-browse-folders")
    }
  }
}
