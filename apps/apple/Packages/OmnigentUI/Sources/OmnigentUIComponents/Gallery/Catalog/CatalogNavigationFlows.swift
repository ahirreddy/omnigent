import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Flows between surfaces: Inbox triage, the command palette and tabs.
enum NavigationFlowCatalog {
  static var entries: [CatalogEntry] {
    [
      .flow(
        .inbox, "triage", "Inbox Triage",
        summary: "Work through requests with J, K and E without opening each session.",
        systemImage: "tray.full", keywords: ["j k e", "keyboard", "triage"],
        script: triage, live: { InboxTriagePlayground().makeView(in: $0.environment) }),
      .flow(
        .palette, "palette-jump", "Command-K to a Session",
        summary: "Open the palette, filter, and jump straight to another session.",
        systemImage: "command", keywords: ["cmd k", "jump", "search"],
        script: paletteJump,
        live: { context in CatalogScenarioPage(.palette, context: context).makeView() }),
      .flow(
        .tabs, "tabs", "Tabs: Open, Close, Reopen",
        summary: "Open a terminal, a browser and a side chat in tabs, close one and reopen it.",
        systemImage: "square.on.square", canvas: .largeScreen,
        keywords: ["terminal", "browser", "side chat", "reopen"],
        script: tabs, live: { TabsPlayground().makeView(in: $0.environment) }),
    ]
  }

  typealias Step<Model> = CatalogFlowScript<Model>.Step

  // MARK: Inbox triage

  static var triage: CatalogFlowScript<InboxViewState> {
    CatalogFlowScript(
      initial: { _ in InboxTriageSamples.state },
      steps: [
        Step(
          "open", "Open the Inbox",
          note: "Three requests in two sessions. J and K move, E acts, Return opens."),
        Step(
          "approve", "E: approve the command", note: "The first request is answered in place."
        ) { state in
          TriageSteps.respond(&state, at: 0, .approve)
        },
        Step(
          "answer", "J, E: answer the question", note: "The question's first answer is chosen."
        ) { state in
          TriageSteps.respond(&state, at: 2, .answer(value: "Keep it between runs"))
        },
        Step("read", "E: mark the update read", note: "Updates have no request; E marks them read.")
        { state in
          if state.items.indices.contains(1) { state.items[1].isUnread = false }
        },
        Step(
          "failed", "E fails: the host is offline",
          note: "Nothing is resolved; the request stays answerable.", branchesFrom: "open"
        ) { state in
          state.items[0].phase = .failed(message: "The host is offline. Reconnect and try again.")
        },
      ],
      render: { state, context in TriageFlowScreen(state: state).makeView(in: context.environment) }
    )
  }

  // MARK: Palette

  static var paletteJump: CatalogFlowScript<PaletteFlowModel> {
    CatalogFlowScript(
      initial: { context in PaletteFlowModel(context: context) },
      steps: [
        Step("conversation", "In a session", note: "Any screen; Command-K works everywhere."),
        Step("open", "Command-K", note: "Commands first, then sessions and servers.") { model in
          model.isOpen = true
        },
        Step(
          "type", "Type to filter", note: "Matching sessions and commands, best first."
        ) { model in
          model.query = "flaky"
        },
        Step(
          "jump", "Return opens it", note: "The palette closes on the chosen session."
        ) { model in
          model.jump(to: "sess_a2")
        },
      ],
      render: { model, context in
        PaletteFlowScreen(model: model, screen: context.screen).makeView(in: context.environment)
      }
    )
  }

  // MARK: Tabs

  static var tabs: CatalogFlowScript<TabsPlaygroundModel> {
    CatalogFlowScript(
      initial: { _ in TabSamples.flowStart },
      steps: [
        Step("one", "One chat tab", note: "A session in its own tab."),
        Step(
          "terminal", "Open a terminal", note: "Command-T, then Terminal on the new-tab page."
        ) { model in
          model.newTab()
          model.replaceSelected(.terminal, "zsh \u{2014} client-core")
        },
        Step(
          "browser", "Open a browser", note: "A web page in a tab beside the session."
        ) { model in
          model.newTab()
          model.replaceSelected(.browser, "Omnigent Docs")
        },
        Step(
          "side-chat", "Open a side chat", note: "Ask a side question without derailing."
        ) { model in
          model.newTab()
          model.replaceSelected(.sideChat, "Why does the refresh test flake?")
        },
        Step(
          "remote", "Open a remote browser", note: "A browser running on the session's host."
        ) { model in
          model.newTab()
          model.replaceSelected(.remoteBrowser, "example.com")
        },
        Step("close", "Close the browser", note: "Command-W closes the selected tab.") { model in
          if let browser = model.tabs.first(where: { $0.kind == .browser }) {
            model.close(browser.id)
          }
        },
        Step("reopen", "Reopen it", note: "Shift-Command-T reopens the last closed tab.") { model in
          model.reopen()
        },
      ],
      render: { model, context in
        CatalogTabsShell(model: model.wrappedValue, screen: context.screen).makeView(
          in: context.environment)
      })
  }
}

enum TriageSteps {
  /// Answers the request at `index` as the Inbox's E (or its buttons) would.
  static func respond(_ state: inout InboxViewState, at index: Int, _ response: DecisionResponse) {
    guard state.items.indices.contains(index) else { return }
    state.items[index].phase = .answered(summary: response.summary)
    state.items[index].isUnread = false
    state.needsYouCount = InboxTriageSamples.sessionsNeedingYou(state.items)
  }
}

private struct TriageFlowScreen {
  @NativeValue var state: InboxViewState

  func makeView(in context: NativeViewContext) -> NativeView {
    CatalogRegion { mounted in
      let page = InboxView(
        state: state,
        actions: InboxActions(
          open: { _ in },
          markRead: { item in
            if let index = state.items.firstIndex(where: { $0.id == item.id }) {
              state.items[index].isUnread = false
            }
          },
          respond: { card, response in
            if let index = state.items.firstIndex(where: { $0.decision?.id == card.id }) {
              TriageSteps.respond(&state, at: index, response)
            }
          }))
      if let mounted {
        page.update(mounted, in: context)
        return mounted
      }
      return page.makeView(in: context)
    }
  }
}

/// The palette flow's state: a playground shell, whether the palette is open and its query.
struct PaletteFlowModel {
  let page: PlaygroundModel
  var isOpen = false
  var query = ""

  init(context: CatalogContext) {
    page = PlaygroundModel(scenario: .streaming, preferences: context.preferences)
  }

  /// The palette's entries for the query, as its own search ranks them.
  var results: (commands: [PaletteEntry], state: PaletteViewState) {
    let state = page.paletteState
    let commands = PaletteCatalog.entries(
      state: state,
      commands: SessionCommandActions(focusComposer: {}, toggleViewMode: {}, openChanges: {}))
    guard !query.isEmpty else { return (commands, state) }
    return (
      PaletteSearch.results(commands, query: query),
      PaletteViewState(
        scope: state.scope, sessions: PaletteSearch.results(state.sessions, query: query),
        servers: PaletteSearch.results(state.servers, query: query),
        hasNextRequest: state.hasNextRequest)
    )
  }

  /// Opens `id` through the palette's own action and shows that session.
  mutating func jump(to id: String) {
    page.paletteActions.perform(.session(id))
    if let session = page.sidebar.list.sessions.first(where: { $0.id == id }) {
      page.conversation.header = SessionHeader(
        id: id, title: session.title,
        status: session.status == .needsResponse ? .needsResponse : .idle)
      page.conversation.decisions = [PreviewData.request(PreviewData.codexCommand, in: id)]
      page.conversation.revision += 1
    }
    isOpen = false
    query = ""
  }
}

private struct PaletteFlowScreen {
  @NativeValue var model: PaletteFlowModel
  let screen: CatalogScreen

  func makeView(in context: NativeViewContext) -> NativeView {
    ObservedContent {
      let page = CatalogShell(model: model.page, screen: screen).makeView(in: context)
      guard model.isOpen else { return page }
      let results = model.results
      let palette = CommandPalette(
        state: results.state, commands: results.commands, context: context
      ) { target in
        if case .session(let id) = target { model.jump(to: id) }
      }
      return CatalogSheetOverlay(
        page: page, sheet: palette, size: .init(width: 640, height: 540), in: context)
    }
  }
}

extension TabSamples {
  /// One chat tab, for the tabs flow.
  static var flowStart: TabsPlaygroundModel {
    let model = TabsPlaygroundModel()
    model.tabs = [TabsPlaygroundModel.chatTab]
    model.selectedID = TabsPlaygroundModel.chatTab.id
    return model
  }
}

/// The shell with its tab strip drawn in place of the titlebar (a nested canvas has no window
/// toolbar), and the selected tab's content.
struct CatalogTabsShell {
  let model: TabsPlaygroundModel
  let screen: CatalogScreen

  func makeView(in context: NativeViewContext) -> NativeView {
    let shell = NativeStack(.horizontal, alignment: .fill)
    if screen.showsSidebar {
      let current = NativeValue<SidebarDestination?>.local(nil)
      let selection = NativeValue(
        get: { current.value },
        set: { destination in
          current.value = destination
          if case .session(let id) = destination { model.openChat(id) }
        })
      let sidebar = SidebarView(
        state: PreviewData.sidebar, selection: selection,
        searchText: .local(""), actions: CatalogActions.sidebar)
      shell.append(sidebar.makeView(in: context), fixed: 272)
      shell.append(contentDivider(vertical: true))
    }
    let page = NativeStack()
    let tabs = CatalogRegion { mounted in
      let strip = TabStrip(state: model.state, actions: model.actions)
      if let mounted {
        strip.update(mounted, in: context)
        return mounted
      }
      return strip.makeView(in: context)
    }
    let row = NativeStack(insets: .init(horizontal: Theme.Spacing.small, vertical: 0))
    row.backdrop = ThemeBackdrop(.card(tint: .surface), in: context, radius: 0)
    row.append(tabs, share: 1)
    page.append(row, fixed: 44)
    page.append(contentDivider())
    let selected = ObservedContent(
      reading: { model.state.selected },
      render: { item in
        if let item { return content(for: item, in: context) }
        return NewTabPage(state: NewTabPageState(), actions: CatalogActions.newTab).makeView(
          in: context)
      })
    page.append(selected, share: 1)
    shell.append(page, share: 1)
    return shell
  }

  private func content(for tab: TabItemState, in context: NativeViewContext) -> NativeView {
    switch tab.kind {
    case .chat:
      return GalleryConversation(
        state: PreviewData.shellConversation, composer: PreviewData.sessionComposer
      ).makeView(in: context)
    case .terminal, .agentTerminal:
      return terminal(tab.title, in: context)
    case .sideChat:
      let page = SideChatTabView(
        state: SideChatTabState(
          phase: TabSamples.sideChatLoaded, sessionTitle: "Refactor token refresh and add tests"),
        openConversation: { model.openChat(PreviewData.sessionID) })
      return page.makeView(in: context)
    case .browser, .agentBrowser:
      return browser(tab, in: context)
    case .remoteBrowser:
      return context.remoteBrowserPreview?() ?? browser(tab, in: context)
    case .pullRequest, .newTab, .newSession, .inbox, .canvas, .automations, .workflows, .usage,
      .project, .grid, .extensionPage:
      let actions = NewTabPageActions(
        newSideChat: { model.replaceSelected(.sideChat, "Side chat 1") },
        newTerminal: { name in model.replaceSelected(.terminal, name ?? "zsh") },
        openBrowser: { model.replaceSelected(.browser, "Omnigent Docs") })
      return NewTabPage(state: TabsPlaygroundModel.newTabState, actions: actions).makeView(
        in: context)
    }
  }

  private func terminal(_ title: String, in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(spacing: 2, insets: .init(Theme.Spacing.large))
    let font = NativeFont.monospacedSystemFont(
      ofSize: context.font(.callout).pointSize, weight: .regular)
    for line in [
      "~/src/omnigent/client-core main", "$ cargo test -p omnigent-core",
      "running 214 tests", "test refresh::expiry ... ok", "$ \u{2588}",
    ] {
      stack.append(contentLabel(line, font: font, color: .white))
    }
    stack.catalogLayer.backgroundColor = NativeColor(white: 0.04, alpha: 1).cgColor
    stack.describeContent("Terminal \(title)")
    return stack
  }

  private func browser(_ tab: TabItemState, in context: NativeViewContext) -> NativeView {
    let address = NativeStack(
      insets: .init(horizontal: 8, vertical: 4),
      views: [context.formDetail(tab.link?.absoluteString ?? "https://omnigent.ai/docs")])
    address.backdrop = ThemeBackdrop(.card(tint: .hover), in: context, radius: 16)
    return NativeStack(
      spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.section),
      views: [
        address, contentLabel(tab.title, font: context.font(.largeTitle, weight: .semibold)),
        contentLabel(
          "Omnigent runs coding agents on your servers and keeps you in the loop.",
          font: context.font(.body), color: .secondaryText),
      ])
  }
}
