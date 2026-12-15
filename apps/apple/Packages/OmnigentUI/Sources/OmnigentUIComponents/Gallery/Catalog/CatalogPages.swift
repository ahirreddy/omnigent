import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Whole screens with realistic data, built on the playground's scenarios.
enum PageCatalog {
  static var entries: [CatalogEntry] {
    [
      .page(
        .transcript, "conversation", "Conversation",
        summary: "The session page: transcript, composer, decisions and the right panel.",
        systemImage: "bubble.left.and.text.bubble.right",
        keywords: ["session", "streaming", "approvals", "finished", "terminal"],
        states: [
          scenario("streaming", "Streaming", .streaming),
          scenario("finished", "Finished", .streaming) { PageSamples.finish($0) },
          scenario("approvals", "Approvals waiting", .approvals),
          scenario("subagents", "Sub-agents", .streaming) { model in
            model.conversation = PreviewData.subagentConversation
          },
          scenario("terminal", "Terminal mode", .terminal),
          scenario("errors", "Errors", .errors),
          scenario("inspector", "Right panel open", .streaming) { model in
            model.showsInspector = true
            model.inspectorTab = .changes
          },
          scenario("long", "3,000 rows", .longTranscript),
        ],
        live: { context in CatalogScenarioPage(.streaming, context: context).makeView() }),
      .page(
        .newSession, "new-session", "New Session",
        summary: "\u{201C}What should we build?\u{201D}, in the shell with the session list.",
        systemImage: "plus.bubble", keywords: ["start", "first run", "empty"],
        states: [
          scenario("ready", "Ready", .newSession),
          scenario("first-run", "First run, no sessions", .empty),
        ]),
      .page(
        .inbox, "inbox", "Inbox",
        summary: "The Inbox in the shell: requests needing you across sessions.",
        systemImage: "tray", keywords: ["triage", "needs you"],
        states: [
          scenario("triage", "Triage", .inbox) { model in model.inbox = InboxTriageSamples.state },
          scenario("approvals", "Pending approvals", .approvals) { model in
            model.selection = .inbox
          },
          scenario("caught-up", "All caught up", .inbox) { model in
            model.inbox = InboxSamples.allRead
          },
        ]),
      .page(
        .inbox, "canvas", "Canvas",
        summary: "Every session as a card on one board.",
        systemImage: "rectangle.3.group", canvas: .largeScreen,
        keywords: ["board", "cards"],
        states: [scenario("board", "Board", .streaming) { model in model.selection = .canvas }]),
      .page(
        .palette, "palette", "Command Palette",
        summary: "Command-K over the conversation.",
        systemImage: "command", keywords: ["cmd k", "jump"],
        states: [
          CatalogState("open", "Open") { context in
            paletteOverlay(in: context)
          }
        ]),
      .page(
        .tabs, "tabs", "Tabs",
        summary: "The shell with a strip of every tab kind, and the tab overview.",
        systemImage: "square.on.square", canvas: .largeScreen,
        keywords: ["tabs", "overview", "terminal", "browser"],
        states: [
          CatalogState("strip", "Every tab kind") { context in
            tabsPage(overview: false, in: context)
          },
          CatalogState("overview", "Tab overview") { context in
            tabsPage(overview: true, in: context)
          },
        ],
        live: { TabsPlayground().makeView(in: $0.environment) }),
      .page(
        .settings, "settings", "Settings",
        summary: "Server settings and Appearance, as the Settings window shows them.",
        systemImage: "gearshape", canvas: .largeScreen,
        keywords: ["server", "appearance", "theme"],
        states: [
          CatalogState("server", "Server") { context in
            ServerSettingsView(
              state: PreviewData.serverSettings, selectedServer: .constant("dbx"),
              actions: ServerSettingsActions()
            ).makeView(in: context.environment)
          },
          CatalogState("appearance", "Appearance") { context in
            NativeScrollPane(
              content: ThemeSettingsView(preferences: context.preferences).makeView(
                in: context.environment))
          },
        ]),
      .page(
        .decisions, "phone-decisions", "Decisions on iPhone",
        summary: "The dock above the touch composer, and the sheet a substantial request opens.",
        systemImage: "iphone", canvas: .phone, keywords: ["iphone", "sheet", "dock"],
        states: [
          CatalogState("dock", "Dock") { phoneDecisions(in: $0.environment) },
          CatalogState("sheet", "Request sheet") { context in
            DecisionSheet(
              state: DecisionSamples.conversation(PreviewData.dockDecisions),
              actions: GalleryActions.conversation, path: .constant([PreviewData.form.id]),
              close: {}
            ).makeView(in: context.environment)
          },
        ],
        live: { DecisionPlayground().makeView(in: $0.environment) }),
      .page(
        .transcript, "phone-reading", "Reading on iPhone",
        summary: "A long running session on iPhone, with a draft kept per session.",
        systemImage: "iphone.gen3", canvas: .phone, keywords: ["iphone", "jump to latest"],
        states: [
          CatalogState("reading", "Reading") { context in
            GalleryConversation(
              state: PhoneReadingSamples.sessions[0], composer: PreviewData.sessionComposer
            )
            .makeView(in: context.environment).catalogNavigationBar(
              PhoneReadingSamples.sessions[0].header.title, in: context.environment)
          }
        ],
        live: { PhoneReadingPlayground().makeView(in: $0.environment) }),
    ]
  }

  /// A page from a playground scenario, optionally adjusted after it loads.
  static func scenario(
    _ id: String, _ title: String, _ scenario: PlaygroundScenario,
    configure: @escaping @MainActor (PlaygroundModel) -> Void = { _ in }
  ) -> CatalogState {
    CatalogState(id, title) { context in
      CatalogScenarioPage(scenario, context: context, configure: configure).makeView()
    }
  }
}

enum PageSamples {
  /// The streaming turn, finished: nothing streams, the session is idle and the composer ready.
  static func finish(_ model: PlaygroundModel) {
    for index in model.conversation.rows.indices {
      model.conversation.rows[index].isStreaming = false
    }
    model.conversation.rows.removeAll { $0.isEphemeral && $0.text.isEmpty }
    model.conversation.header.status = .idle
    model.conversation.revision += 1
    model.composer = PreviewData.idleSessionComposer
  }
}

struct CatalogScenarioPage {
  let model: PlaygroundModel
  let context: CatalogContext

  init(
    _ scenario: PlaygroundScenario, context: CatalogContext,
    configure: @MainActor (PlaygroundModel) -> Void = { _ in }
  ) {
    model = PlaygroundModel(scenario: scenario, preferences: context.preferences)
    self.context = context
    configure(model)
  }

  func makeView() -> NativeView {
    CatalogShell(model: model, screen: context.screen).makeView(in: context.environment)
  }
}

/// An explicit right column keeps the inspector visible in offscreen renders.
struct CatalogShell {
  let model: PlaygroundModel
  let screen: CatalogScreen

  func makeView(in context: NativeViewContext) -> NativeView {
    let values = NativeValue.constant(model)
    let columns = NativeStack(.horizontal, alignment: .fill)
    if screen.showsSidebar {
      let sidebar = CatalogRegion { mounted in
        let page = SidebarView(
          state: model.sidebar, selection: values.selection,
          searchText: values.search, actions: model.sidebarActions)
        if let mounted {
          page.update(mounted, in: context)
          return mounted
        }
        return page.makeView(in: context)
      }
      columns.append(sidebar, fixed: 272)
      columns.append(contentDivider(vertical: true))
    }
    let destination = PlaygroundDestination(model: model, separateInspector: true, in: context)
    let title = ObservedContent(
      reading: { model.navigationTitle },
      render: { title in
        destination.catalogNavigationBar(title, in: context)
      })
    columns.append(title, share: 1)
    if screen.size.width >= 1100 {
      let inspector = CatalogRegion { mounted in
        guard model.showsInspector, model.selection != .newSession else { return nil }
        let page = WorkspaceInspector(
          state: model.conversation, actions: model.conversationActions,
          slots: WorkspaceSlots(), tab: values.inspectorTab)
        if let mounted {
          page.update(mounted, in: context)
          return mounted
        }
        return page.makeView(in: context)
      }
      let container = ObservedContent(
        reading: { model.showsInspector && model.selection != .newSession },
        render: { visible in
          guard visible else { return nil }
          let row = NativeStack(.horizontal, alignment: .fill)
          row.append(contentDivider(vertical: true))
          row.append(inspector, fixed: 340)
          return row
        })
      columns.append(container)
    }
    return columns
  }
}

extension PageCatalog {
  static func tabsPage(overview: Bool, in context: CatalogContext) -> NativeView {
    let model = TabsPlaygroundModel()
    let page = CatalogTabsShell(model: model, screen: context.screen).makeView(
      in: context.environment)
    guard overview else { return page }
    let tabs = TabOverviewSheet(state: model.state, actions: model.actions, dismiss: {})
    return CatalogSheetOverlay(
      page: page, sheet: tabs.makeView(in: context.environment),
      size: .init(width: 820, height: 600), in: context.environment)
  }

  static func paletteOverlay(in context: CatalogContext) -> NativeView {
    let scenario = CatalogScenarioPage(.streaming, context: context)
    return CatalogSheetOverlay(
      page: scenario.makeView(), sheet: scenario.model.palette(in: context.environment),
      size: .init(width: 640, height: 540), in: context.environment)
  }

  static func phoneDecisions(in context: NativeViewContext) -> NativeView {
    let page = ConversationScreen(
      state: DecisionSamples.conversation(PreviewData.dockDecisions),
      composer: DecisionSamples.composer, draft: .local(""), showsInspector: .local(false),
      actions: GalleryActions.conversation, composerActions: GalleryActions.composer)
    return page.makeView(in: context).catalogNavigationBar(
      PreviewData.shellConversation.header.title, in: context)
  }
}

/// A modal drawn in the page so an offscreen export includes it.
final class CatalogSheetOverlay: NativeLayoutView {
  private let page: NativeView
  private let dim = NativeView(frame: .zero)
  private let sheet: NativeStack
  private let size: CGSize

  init(page: NativeView, sheet content: NativeView, size: CGSize, in context: NativeViewContext) {
    self.page = page
    self.size = size
    sheet = NativeStack()
    super.init(frame: .zero)
    dim.catalogLayer.backgroundColor = NativeColor.black.withAlphaComponent(0.25).cgColor
    sheet.backdrop = ThemeBackdrop(
      .card(tint: .surface, stroke: .border), in: context, radius: Theme.Radius.large)
    sheet.catalogLayer.cornerRadius = Theme.Radius.large
    sheet.catalogLayer.masksToBounds = true
    sheet.append(content, share: 1)
    addSubview(page)
    addSubview(dim)
    addSubview(sheet)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func arrange(in rect: CGRect) {
    page.place(in: rect)
    dim.place(in: rect)
    let width = max(0, min(rect.width - 2 * Theme.Spacing.extraLarge, size.width))
    let height = max(0, min(rect.height - 2 * Theme.Spacing.extraLarge, size.height))
    sheet.place(
      in: CGRect(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height))
  }
}
