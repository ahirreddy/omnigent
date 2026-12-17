import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A shared destination for the interactive playground and the catalog's framed screen.
final class PlaygroundDestination: NativeSlot {
  let model: PlaygroundModel
  private let slots: @MainActor () -> WorkspaceSlots
  private let separateInspector: Bool
  private var context: NativeViewContext
  private let observation = NativeObservation()
  private var displayed: SidebarDestination?
  private var hasContent = false

  init(
    model: PlaygroundModel, slots: @escaping @MainActor () -> WorkspaceSlots = { WorkspaceSlots() },
    separateInspector: Bool = false,
    in context: NativeViewContext
  ) {
    self.model = model
    self.slots = slots
    self.separateInspector = separateInspector
    self.context = context
    super.init(frame: .zero)
    update(in: context)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func update(in context: NativeViewContext) {
    self.context = context
    observation.observe { [weak self] in self?.refresh() }
  }

  private func refresh() {
    let destination = model.selection
    let current = hasContent && destination == displayed ? content : nil
    displayed = destination
    hasContent = true
    let values = NativeValue.constant(model)
    switch destination {
    case .newSession, .nestedSession, nil:
      let page = NewSessionPage(
        draft: values.startDraft, composer: model.startComposer,
        actions: model.startActions,
        importSessions: model.sidebar.list.sessions.isEmpty ? importSessions : nil)
      if let current {
        page.update(current, in: context)
      } else {
        content = page.makeView(in: context)
      }
    case .inbox:
      let page = InboxView(state: model.inbox, actions: model.inboxActions)
      if let current {
        page.update(current, in: context)
      } else {
        content = page.makeView(in: context)
      }
    case .canvas:
      let page = CanvasView(
        state: PreviewData.canvas(model.sidebar.list.sessions),
        actions: CanvasActions { [model] in model.selection = .session($0) })
      if let current {
        page.update(current, in: context)
      } else {
        content = page.makeView(in: context)
      }
    case .session:
      let page = conversation(values)
      if let current {
        page.update(current, in: context)
      } else {
        content = page.makeView(in: context)
      }
    case .automations, .workflows, .usage, .extensionPage, .grid, .project:
      showSample(destination)
    }
  }

  private func showSample(_ destination: SidebarDestination?) {
    switch destination {
    case .automations:
      content = AutomationsView(state: PreviewData.automations, actions: AutomationsActions())
        .makeView(in: context)
    case .workflows:
      content = WorkflowsView(state: PreviewData.workflows, actions: WorkflowsActions()).makeView(
        in: context)
    case .usage:
      content = UsageView(
        state: PreviewData.usage, actions: UsageActions(formatCost: PreviewData.cost)
      ).makeView(in: context)
    case .extensionPage:
      content = ExtensionPageView(
        state: PreviewData.extensionPage, channel: ExtensionFrameChannel(), actions: .inert
      ).makeView(in: context)
    case .grid:
      content = contentCaption("Session Grid", symbol: "square.grid.2x2", in: context)
    case .project:
      content = PreviewData.projectBoard(in: context) { [model] in model.selection = .session($0) }
    default: break
    }
  }

  private var importSessions: @MainActor () -> Void { {} }

  private func conversation(_ values: NativeValue<PlaygroundModel>) -> ConversationScreen {
    let extras = ConversationExtras(
      sessionActions: model.sidebarActions.sessions, slots: slots(),
      share: (model.share, model.shareActions), forkActions: { [model] in model.forkActions })
    return ConversationScreen(
      state: model.conversation, composer: model.composer, draft: values.draft,
      showsInspector: separateInspector ? .constant(false) : values.showsInspector,
      inspectorTab: values.inspectorTab, mode: values.mode, fork: values.fork,
      actions: model.conversationActions,
      composerActions: model.composerActions, extras: extras
    ) { [model] context in
      TerminalPlaceholderView(harness: model.conversation.header.settings?.harness).makeView(
        in: context)
    }
  }
}
