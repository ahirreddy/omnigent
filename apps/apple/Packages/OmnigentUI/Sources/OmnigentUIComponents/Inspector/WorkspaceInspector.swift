public import OmnigentPlatform
import OmnigentWorkspaceUI

#if os(macOS)
  public import AppKit
  private typealias PanelHeader = MacWorkspaceInspectorHeader
#else
  public import UIKit
  private typealias PanelHeader = MobileWorkspaceInspectorHeader
#endif

#if os(iOS)
  extension NativeViewContext {
    var showsInspectorSheetClose: Bool {
      get { self[ShowsInspectorSheetCloseOption.self] }
      set { self[ShowsInspectorSheetCloseOption.self] = newValue }
    }

    private enum ShowsInspectorSheetCloseOption: NativeContextKey {
      static let defaultValue: Bool = false
    }
  }
#endif

/// The right panel, laid out like the web's workspace rail: the fixed tabs with the "Open
/// new" menu, the panel picker and the full-screen toggle, then the files and diffs open as
/// tabs, then the shown tab.
public struct WorkspaceInspector {
  fileprivate let state: ConversationViewState
  fileprivate let actions: ConversationActions
  fileprivate let slots: WorkspaceSlots
  fileprivate let tab: NativeValue<InspectorTab>
  fileprivate let maximized: NativeValue<Bool>?
  /// Creates the panel.
  /// - Parameters:
  ///   - state: The conversation.
  ///   - actions: Host actions.
  ///   - slots: Tab content, open files and the "Open new" menu.
  ///   - tab: The selected fixed tab.
  ///   - maximized: Whether the panel fills the conversation; `nil` hides Full Screen.
  public init(
    state: ConversationViewState, actions: ConversationActions, slots: WorkspaceSlots,
    tab: NativeValue<InspectorTab>, maximized: NativeValue<Bool>? = nil
  ) {
    self.state = state
    self.actions = actions
    self.slots = slots
    self.tab = tab
    self.maximized = maximized
  }

  /// Builds the workspace inspector with the selected panel.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = InspectorPanelView(frame: .zero)
    update(view, in: context)
    return view
  }

  /// Refreshes the inspector controls and the contents of the selected panel.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? InspectorPanelView)?.show(self, in: context)
  }
}

struct InspectorHeader {
  let selection: InspectorTab?
  let commands: InspectorTrailingControls
  let sections: [InspectorMenuSection]
  let isMaximized: Bool
  let heading: String?
}

/// The tab row's trailing controls, as on the web: "Open new" (+), the panel picker that also
/// lists the open files, and Full Screen.
struct InspectorTrailingControls {
  let openNewSections: (@MainActor () -> [InspectorMenuSection])?
  let panels: [InspectorTab]
  let documents: InspectorDocuments?
  let maximized: NativeValue<Bool>?
  let label: (InspectorTab) -> String
  let select: (InspectorTab) -> Void

}

/// Each built-in panel owns the update that preserves its controls and scroll position.
protocol InspectorDestination {
  func makeView(in context: NativeViewContext) -> NativeView
  func update(_ view: NativeView, in context: NativeViewContext)
}

extension SessionInspectorView: InspectorDestination {}
extension ChangedFilesFallback: InspectorDestination {}
extension AgentsPanel: InspectorDestination {}
extension TasksPanel: InspectorDestination {}
extension PullRequestsPanel: InspectorDestination {}
extension PullRequestList: InspectorDestination {}

final class InspectorPanelView: NativeLayoutView {
  private let header = PanelHeader(frame: .zero)
  private let surface = ThemeBackdrop(.card(tint: .surface), in: .init())
  private let observation = NativeObservation()
  private var session: String?
  private var destination: ObjectIdentifier?
  private var active: NativeView?

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(surface)
    addSubview(header)
  }

  func show(_ source: WorkspaceInspector, in context: NativeViewContext) {
    if session != source.state.header.id {
      session = source.state.header.id
      display(nil)
    }
    var environment = context
    environment.presentationAnchor = self
    environment.conversationActions = source.actions
    #if os(macOS)
      let inline = source.maximized?.value != true
      surface.configure(
        inline ? .glass() : .canvas, in: environment, radius: inline ? Theme.Radius.large : 0)
    #else
      surface.configure(.card(tint: .surface), in: environment)
    #endif
    observation.observe { [weak self] in self?.refresh(source, in: environment) }
  }

  private func refresh(_ source: WorkspaceInspector, in context: NativeViewContext) {
    let slots = source.slots
    let documents = slots.visibleDocuments
    let labels = InspectorTabLabels(state: source.state, slots: slots)
    let tabs = labels.tabs
    let current = source.tab.value
    let tab = tabs.contains(current) ? current : tabs.first ?? .agents
    let selected: InspectorTab? = documents?.selected == nil ? tab : nil
    let commands = InspectorTrailingControls(
      openNewSections: slots.openNew, panels: tabs, documents: documents,
      maximized: source.maximized, label: labels.label(for:),
      select: { panel in
        documents?.showPanel()
        source.tab.value = panel
      })
    let model = InspectorHeader(
      selection: selected, commands: commands, sections: slots.openNew?() ?? [],
      isMaximized: source.maximized?.value == true, heading: selected.map(labels.label(for:)))
    header.show(model, environment: context)
    if let documents, documents.selected != nil {
      display(documents.content)
    } else {
      show(tab, source: source, in: context)
    }
    requestLayout()
  }

  private func show(_ tab: InspectorTab, source: WorkspaceInspector, in context: NativeViewContext)
  {
    let slots = source.slots
    let state = source.state
    let actions = source.actions
    switch tab {
    case .files:
      display(
        slots.files
          ?? inspectorCentered(
            contentIcon("folder", size: 34), contentLabel("Files", font: context.font(.headline)),
            contentLabel(
              "The session's files appear here when its host is connected.",
              font: context.font(.body), color: .secondaryText)))
    case .changes:
      if let changes = slots.changes {
        display(changes)
      } else {
        display(ChangedFilesFallback(state: state), in: context)
      }
    case .search: showSearch(slots, in: context)
    case .pullRequests: showPullRequests(source, in: context)
    case .tasks:
      if let tasks = slots.tasks { display(TasksPanel(content: tasks.content()), in: context) }
    case .agents:
      if let agents = slots.agents {
        display(agents)
      } else {
        display(AgentsPanel(state: state, open: actions.openSession), in: context)
      }
    case .info: display(SessionInspectorView(state: state, actions: actions), in: context)
    }
  }

  private func showPullRequests(_ source: WorkspaceInspector, in context: NativeViewContext) {
    let slots = source.slots
    let state = source.state
    let actions = source.actions
    if let linked = slots.pullRequests {
      display(
        PullRequestsPanel(
          state: linked, extras: slots.pullRequestPanel, open: actions.openURL,
          refresh: slots.refreshPullRequests), in: context)
    } else {
      display(
        PullRequestList(pullRequests: state.pullRequests, open: actions.openURL), in: context)
    }
  }

  private func showSearch(_ slots: WorkspaceSlots, in context: NativeViewContext) {
    #if os(macOS)
      if let search = slots.contentSearch {
        let panel = active as? MacContentSearchView ?? MacContentSearchView(frame: .zero)
        search.update(panel, context: context)
        display(panel)
        return
      }
    #endif
    display(slots.search)
  }

  private func display<Panel: InspectorDestination>(_ panel: Panel, in context: NativeViewContext) {
    let kind = ObjectIdentifier(Panel.self)
    if let active, destination == kind {
      panel.update(active, in: context)
    } else {
      display(panel.makeView(in: context))
      destination = kind
    }
  }

  private func display(_ next: NativeView?) {
    guard active !== next else { return }
    active?.removeFromSuperview()
    destination = nil
    active = next
    if let next { addSubview(next) }
  }

  override func arrange(in rect: CGRect) {
    surface.place(in: rect)
    let height = min(rect.height, header.contentSizeThatFits(width: rect.width).height)
    header.place(in: CGRect(x: 0, y: 0, width: rect.width, height: height))
    active?.place(in: CGRect(x: 0, y: height, width: rect.width, height: rect.height - height))
  }
}
