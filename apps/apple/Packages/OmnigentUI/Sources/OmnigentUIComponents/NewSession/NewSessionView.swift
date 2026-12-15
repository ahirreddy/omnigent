public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The new-session sheet: pick a host, harness and agent, a workspace on that host and an
/// optional model, then create. Availability comes from the core and is shown as the reason the
/// Create button is disabled. An uncertain creation blocks another until the user has checked.
public struct NewSessionView {
  fileprivate let state: NewSessionViewState
  fileprivate let actions: NewSessionActions

  fileprivate let initialSelection: CreationSelection

  /// Creates the sheet.
  /// - Parameters:
  ///   - state: Catalog, folders, models and request state.
  ///   - actions: Host actions.
  ///   - initialSelection: A preselected host, agent or workspace.
  public init(
    state: NewSessionViewState, actions: NewSessionActions,
    initialSelection: CreationSelection = CreationSelection()
  ) {
    self.state = state
    self.actions = actions
    self.initialSelection = initialSelection
  }

  /// Mounts a new form with its own editable draft.
  public func makeView(in context: NativeViewContext) -> NativeView {
    ContentFormHost(self) { SessionCreationDraft(input: $0).page(in: context) }
  }

  /// Refreshes the catalog and submission status without replacing the user's draft.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? ContentFormHost<Self>)?.input.value = self
  }
}

private final class SessionCreationDraft {
  let input: NativeValue<NewSessionView>
  @NativeValue var selection: CreationSelection
  @NativeValue var harness: String
  @NativeValue var title: String
  @NativeValue var firstMessage: String

  init(input: NativeValue<NewSessionView>) {
    self.input = input
    _selection = .local(input.value.initialSelection)
    _harness = .local("")
    _title = .local("")
    _firstMessage = .local("")
  }

  private var state: NewSessionViewState { input.value.state }
  private var actions: NewSessionActions { input.value.actions }
  private var catalog: CreationCatalog? { state.catalog.value }

  private var harnesses: [String] {
    let ids = (catalog?.agents ?? []).compactMap { $0.harness }.filter { !$0.isEmpty }
    return Array(Set(ids)).sorted()
  }

  private var agents: [CreationAgent] {
    (catalog?.agents ?? []).filter { harness.isEmpty || $0.harness == harness }
  }

  private var isBusy: Bool {
    if case .creating = state.phase { return true }
    return false
  }

  private var isUncertain: Bool {
    if case .uncertain = state.phase { return true }
    return false
  }

  private var blockedReason: String? {
    if catalog == nil { return "Load the hosts and agents first." }
    if isUncertain { return "Check Sessions before creating another." }
    if title.count > 120 { return "Titles can be up to 120 characters." }
    return actions.unavailableReason(selection)
  }

  func page(in context: NativeViewContext) -> NativeView {
    let page = PageSheet(
      "New Session", action: "Create", identifier: "create-session", in: context,
      cancel: { [self] in if !isBusy { actions.cancel() } },
      submit: { [self] in
        guard !isBusy, blockedReason == nil else { return }
        actions.create(selection, title, firstMessage)
      })
    page.validate { [self] in
      .init(enabled: blockedReason == nil, busy: isBusy, reason: blockedReason)
    }
    page.fields.append(
      ObservedContent(
        reading: { [self] in isBusy },
        render: { [self] busy in
          let values = context.setting(\.isEnabled, context.isEnabled && !busy)
          return NativeStack(
            spacing: Theme.Spacing.medium,
            views: [
              values.formSection(
                "Where",
                views: [
                  ObservedContent(
                    reading: { [self] in state.catalog },
                    render: { phase in
                      self.destination(phase, in: values)
                    })
                ]),
              workspace(in: values),
              values.formSection(
                "Conversation",
                views: [
                  ContentField("Title (optional)", text: $title, in: values).named(
                    "creation-title"),
                  ContentField(
                    "What should the agent work on?", text: $firstMessage, lines: 3...8, in: values
                  )
                  .named("creation-first-message"),
                  values.formDetail(
                    "The first message is kept as a draft in the new session, so you can review it before sending."
                  ),
                ]),
            ])
        }))
    page.fields.append(ObservedContent { [self] in status(in: context) })
    return page
  }

  private func setSelection(_ next: CreationSelection) {
    var value = next
    let changedHost = selection.hostId != next.hostId
    guard changedHost || selection.agentId != next.agentId else { return }
    if changedHost { value.workspace = "" }
    value.model = nil
    selection = value
    actions.selectionChanged?(value)
  }

  private var harnessBinding: NativeValue<String> {
    NativeValue(
      get: { self.harness },
      set: { [self] value in
        harness = value
        guard !agents.contains(where: { $0.id == selection.agentId }) else { return }
        var next = selection
        next.agentId =
          agents.first { agent in
            var candidate = selection
            candidate.agentId = agent.id
            return actions.unavailableReason(candidate) == nil
          }?.id ?? agents.first?.id ?? ""
        setSelection(next)
      })
  }

  private func catalogError(_ message: String, in context: NativeViewContext) -> NativeView {
    let line = NativeStack(spacing: Theme.Spacing.small)
    line.append(
      contentCaption(
        message, symbol: "exclamationmark.triangle.fill", in: context,
        color: Theme.failure.resolve(in: context), selectable: true))
    if actions.reload != nil {
      line.append(
        ContentAction("Try Again", in: context) { self.actions.reload?() }
          .named("creation-catalog-retry"))
    }
    return line.named("creation-catalog-error")
  }

  private func destination(_ phase: LoadPhase<CreationCatalog>, in context: NativeViewContext)
    -> NativeView
  {
    switch phase {
    case .idle, .loading:
      return LoadingCaptionView(title: "Loading hosts and agents")
    case .failed(let message):
      return catalogError(message, in: context)
    case .loaded(let catalog):
      let destination = NativeValue(get: { self.selection }, set: setSelection)
      let hosts = catalog.hosts.map { host in
        let detail =
          host.isAvailable ? "" : (host.sandboxProvider == nil ? " (Offline)" : " (Managed)")
        return (host.hostId, host.name + detail)
      }
      let choices = harnesses.map { ($0, HarnessAppearance(harness: $0).label) }
      return NativeStack(
        spacing: Theme.Spacing.medium,
        views: [
          context.formChoice(
            "Host", selection: destination.hostId,
            options: [("", "Choose a host")] + hosts, identifier: "creation-host"),
          context.formChoice(
            "Harness", selection: harnessBinding,
            options: [("", "Any harness")] + choices, identifier: "creation-harness"),
          ObservedContent(
            reading: { self.harness },
            render: { [self] _ in
              let options = agents.map { ($0.id, $0.name.isEmpty ? $0.id : $0.name) }
              return context.formChoice(
                "Agent", selection: destination.agentId,
                options: [("", "Choose an agent")] + options, identifier: "creation-agent")
            }),
          ObservedContent(
            reading: { self.selection.agentId },
            render: { agentID in
              guard
                let description = catalog.agents.first(where: { $0.id == agentID })?.description,
                !description.isEmpty
              else { return nil }
              return context.formDetail(description)
            }),
        ])
    }
  }

  private func workspace(in context: NativeViewContext) -> NativeView {
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    let field = ContentField("/absolute/path/on/host", text: $selection.workspace, in: context)
    field.setFont(Theme.codeFont)
    #if os(iOS)
      field.field.autocapitalizationType = .none
      field.field.autocorrectionType = .no
    #endif
    row.append(field.named("creation-workspace"), share: 1)
    row.append(
      ObservedContent(
        reading: { self.state.workspaces },
        render: { phase in
          if phase.isLoading { return inspectorSpinner() }
          guard let folders = phase.value, !folders.isEmpty else { return nil }
          let menu = contentMenu("Choose a Folder", symbol: "folder", iconOnly: true, in: context) {
            folders.map { folder in
              .action(.init(title: folder.path) { self.selection.workspace = folder.path })
            }
          }.named("creation-workspace-choices")
          menu.explain("Choose a folder the host knows")
          return menu
        }))
    return context.formSection(
      "Workspace and Model",
      views: [
        row,
        ObservedContent { [self] in
          state.workspaces.errorMessage.map {
            context.formDetail("Folders could not be loaded: \($0) Enter an absolute path.")
          }
        },
        ObservedContent(
          reading: { self.state.models },
          render: { [self] phase in
            let models = phase.value?.filter { !$0.hidden } ?? []
            let options = models.map { (Optional($0.model ?? $0.id), $0.label) }
            let enabled = context.isEnabled && !options.isEmpty
            let picker = context.setting(\.isEnabled, enabled).formChoice(
              "Model", selection: $selection.model,
              options: [(nil, "Harness default")] + options, identifier: "creation-model")
            let group = NativeStack(spacing: Theme.Spacing.small, views: [picker])
            if phase.isLoading { group.append(LoadingCaptionView(title: "Loading models")) }
            if let error = phase.errorMessage {
              group.append(context.formDetail("Models could not be loaded: \(error)"))
            }
            return group
          }),
      ])
  }

  private func status(in context: NativeViewContext) -> NativeView? {
    switch state.phase {
    case .editing:
      guard catalog != nil, let reason = blockedReason else { return nil }
      return contentCaption(reason, symbol: "info.circle", in: context).named(
        "creation-blocked-reason")
    case .creating:
      return LoadingCaptionView(title: "Creating the session")
    case .failed(let message):
      return contentCaption(
        message, symbol: "exclamationmark.triangle.fill", in: context,
        color: Theme.failure.resolve(in: context), selectable: true
      ).named("creation-error")
    case .uncertain(let message):
      let line = contentCaption(
        message, symbol: "questionmark.circle.fill", in: context,
        color: Theme.warning.resolve(in: context)
      ).named("creation-uncertain")
      let group = context.formSection(views: [line])
      if let action = actions.acknowledgeUncertain {
        group.append(
          ContentAction("I Checked Sessions, Allow Another", in: context, action: action)
            .named("creation-acknowledge-uncertain"))
      }
      return group
    }
  }
}
