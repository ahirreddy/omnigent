import OmnigentCoreFFI
import OmnigentStores
import OmnigentUIComponents

/// The composer's session tools: side chats, goals, PR review comments and the liveness row.
extension ConversationContainer {
  /// Keeps the composer chip's PRs current while the chat shows.
  var composerWatch: (@MainActor (Bool) async -> Void)? {
    guard showsWorkspaceFiles, let panel else { return nil }
    return { resumed in await panel.watch(.composer, resumed: resumed) }
  }

  var extras: ComposerExtraActions {
    let conversation = conversation
    var extras = ComposerAdapter.extras(
      conversation.composer, isRunning: { conversation.isRunning }, reconnect: retry,
      prompts: { ComposerAdapter.prompts(conversation) })
    if let settings = conversation.header?.settings, !settings.isSideChat,
      settings.sideChatSourceId == nil
    {
      let composer = conversation.composer
      extras.pasteTarget = ComposerPasteTarget(owner: composer) { name, type, data, isTextPaste in
        composer.stagePastedFile(
          filename: name, mediaType: type, data: data, isTextPaste: isTextPaste
        ).map { String($0) }
      }
    }
    SessionToolsAdapter.add(to: &extras, store: conversation, summary: summary, routes: toolRoutes)
    if let panel {
      let composer = conversation.composer
      let showPullRequests = showPullRequestInspector
      extras.openReviewComment = { id in
        guard let comment = composer.reviewComments.first(where: { $0.id == id }) else { return }
        showPullRequests()
        Task { await panel.revealLocalComment(comment) }
      }
      extras.deleteReviewComment = { id in Task { await panel.deleteLocalComment(id) } }
    }
    if !ComposerAdapter.isReadOnly(conversation), let workflows {
      extras.runWorkflow = WorkflowComposerAdapter.runSource(
        composer: conversation.composer, store: workflows.store, sharing: workflows.sharing,
        blockedReason: { TasksAdapter.blockedReason(conversation) })
    }
    extras.designRequests = DesignRequestAdapter.actions(designOutbox)
    let fork = forkSession
    extras.liveness.fork = fork
    if !conversation.isClosed, !conversation.isOffline, let header = conversation.header,
      !header.isPlaceholder, header.settings?.closed != true, header.readOnly,
      (header.permissionLevel ?? 1) >= 1
    {
      extras.forkToContinue = fork
    }
    addHostMoves(to: &extras.liveness, sheets: livenessSheets)
    let signInOpener = signInOpener
    let serverURL = server?.baseUrl
    var openSettings: (@MainActor (ServerSettingsPane) -> Void)?
    var openHarness: (@MainActor (HarnessSettingsFocus) -> Void)?
    if let openSettingsAt {
      openSettings = { pane in openSettingsAt(.server(url: serverURL, pane: pane)) }
      openHarness = { focus in openSettingsAt(.harness(url: serverURL, focus: focus)) }
    }
    extras.dismissQuickAnswer = ComposerAdapter.dismissQuickAnswer(conversation)
    extras.shellHint = { draft in ComposerAdapter.shellHint(conversation, draft: draft) }
    extras.mcp = ComposerAdapter.mcpActions(
      conversation.composer.mcp, signIn: { url in await signInOpener.open(url) },
      openSettings: openSettings, openHarness: openHarness)
    return extras
  }

  /// The session menu's Fork copies the whole session.
  func forkable(_ actions: SessionListActions) -> SessionListActions {
    var actions = actions
    if let fork = forkSession { actions.fork = { _ in fork() } }
    return actions
  }
}
