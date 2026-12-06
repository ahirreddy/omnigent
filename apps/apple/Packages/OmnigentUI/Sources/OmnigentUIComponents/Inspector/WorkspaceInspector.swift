public import SwiftUI

#if os(iOS)
  extension EnvironmentValues {
    @Entry var showsInspectorSheetClose = false
  }
#endif

/// The right panel, laid out like the web's workspace rail: the fixed tabs with the "Open
/// new" menu, the panel picker and the full-screen toggle, then the files and diffs open as
/// tabs, then the shown tab.
public struct WorkspaceInspector: View {
  private let state: ConversationViewState
  private let actions: ConversationActions
  private let slots: WorkspaceSlots
  @Binding private var tab: InspectorTab
  private let maximized: Binding<Bool>?
  #if os(iOS)
    @Environment(\.showsInspectorSheetClose) private var showsSheetClose
    @Environment(\.dismiss) private var dismiss
  #endif

  /// Creates the panel.
  /// - Parameters:
  ///   - state: The conversation.
  ///   - actions: Host actions.
  ///   - slots: Tab content, open files and the "Open new" menu.
  ///   - tab: The selected fixed tab.
  ///   - maximized: Whether the panel fills the conversation; `nil` hides Full Screen.
  public init(
    state: ConversationViewState, actions: ConversationActions, slots: WorkspaceSlots,
    tab: Binding<InspectorTab>, maximized: Binding<Bool>? = nil
  ) {
    self.state = state
    self.actions = actions
    self.slots = slots
    _tab = tab
    self.maximized = maximized
  }

  private var labels: InspectorTabLabels { InspectorTabLabels(state: state, slots: slots) }

  private var tabs: [InspectorTab] { labels.tabs }

  /// A hidden selection falls back to the first available tab.
  private var shownTab: InspectorTab { tabs.contains(tab) ? tab : tabs.first ?? .agents }

  private var documents: InspectorDocuments? { slots.visibleDocuments }

  /// A file or diff tab is on screen instead of the fixed tab.
  private var showsDocument: Bool { documents?.selected != nil }

  /// The panel.
  public var body: some View {
    #if os(macOS)
      let commands = InspectorTrailingControls(
        openNewSections: slots.openNew, panels: tabs, documents: documents, maximized: maximized,
        label: label(for:), select: select)
      MacWorkspaceInspector(
        session: state.header.id, selection: showsDocument ? nil : shownTab,
        retainsFiles: slots.showsWorkspaceFiles && slots.files != nil, commands: commands,
        sections: slots.openNew?() ?? [], isMaximized: maximized?.wrappedValue == true,
        heading: showsDocument ? nil : label(for: shownTab),
        search: !showsDocument && shownTab == .search ? slots.contentSearch : nil, panel: macPanel
      )
      .environment(\.conversationActions, actions)
    #else
      VStack(spacing: 0) {
        HStack(spacing: Theme.Spacing.extraSmall) {
          ViewThatFits(in: .horizontal) {
            systemTabPicker(showsTitles: true)
            systemTabPicker(showsTitles: false)
          }
          .layoutPriority(1)
          Spacer(minLength: 0)
          InspectorTrailingControls(
            openNewSections: slots.openNew, panels: tabs, documents: documents,
            maximized: maximized,
            label: label(for:), select: select)
          if showsSheetClose {
            Button("Close right sidebar", systemImage: "xmark") { dismiss() }
              .labelStyle(.iconOnly)
              .accessibilityIdentifier("close-inspector-sheet")
          }
        }
        .padding(Theme.Spacing.small)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("inspector-tabs")
        if let documents, !documents.tabs.isEmpty {
          InspectorDocumentStrip(documents: documents)
        }
        if !showsDocument {
          Text(label(for: shownTab))
            .font(Theme.Typography.label)
            .accessibilityAddTraits(.isHeader)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Theme.Spacing.large)
            .padding(.bottom, Theme.Spacing.small)
        }
        Divider()
        content.id(state.header.id)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      .background(ThemeColor.surface)
      .environment(\.conversationActions, actions)
    #endif
  }

  #if os(macOS)
    private var macPanel: AnyView {
      if !showsDocument, shownTab == .files, let files = slots.files { return files }
      return AnyView(content)
    }
  #endif

  /// Shows a fixed tab, setting aside any open file or diff.
  private func select(_ item: InspectorTab) {
    documents?.showPanel()
    tab = item
  }

  #if !os(macOS)
    private func systemTabPicker(showsTitles: Bool) -> some View {
      Picker("Right panel tab", selection: Binding(get: { shownTab }, set: select)) {
        ForEach(tabs) { tab in
          let title = label(for: tab)
          Group {
            if showsTitles {
              Text(tab.shortTitle)
            } else {
              Label(title, systemImage: tab.systemImage).labelStyle(.iconOnly)
            }
          }
          .help(title)
          .accessibilityLabel(title)
          .tag(tab)
        }
      }
      .pickerStyle(.segmented)
      .tint(Theme.secondary)
      .labelsHidden()
      .accessibilityLabel("Right panel tab")
      .accessibilityHint("Switches the right panel")
    }
  #endif

  private func label(for tab: InspectorTab) -> String { labels.label(for: tab) }

  @ViewBuilder private var content: some View {
    if let documents, documents.selected != nil {
      documents.content
    } else {
      switch shownTab {
      case .files:
        if let files = slots.files {
          files
        } else {
          ContentUnavailableView(
            "Files", systemImage: "folder",
            description: Text("The session's files appear here when its host is connected."))
        }
      case .changes:
        if let changes = slots.changes {
          changes
        } else {
          ChangedFilesFallback(state: state)
        }
      case .search:
        slots.search
      case .pullRequests:
        if let pullRequests = slots.pullRequests {
          PullRequestsPanel(
            state: pullRequests, extras: slots.pullRequestPanel, open: actions.openURL,
            refresh: slots.refreshPullRequests)
        } else {
          PullRequestList(pullRequests: state.pullRequests, open: actions.openURL)
        }
      case .tasks:
        if let tasks = slots.tasks {
          TasksTab(slot: tasks)
        }
      case .agents:
        if let agents = slots.agents {
          agents
        } else {
          AgentsPanel(state: state, open: actions.openSession)
        }
      case .info:
        SessionInspectorView(state: state, actions: actions)
      }
    }
  }
}

/// The Tasks tab, reading its content as it draws.
private struct TasksTab: View {
  let slot: TasksSlot

  var body: some View {
    TasksPanel(content: slot.content())
  }
}
