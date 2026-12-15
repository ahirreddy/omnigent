#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import OmnigentViewTesting
  import Testing

  @testable import OmnigentUIComponents

  /// Mount a conversation in the same titlebar owner as the application.
  @MainActor
  func inspectorToolbarWindow(state: ConversationViewState, extras: ConversationExtras) async throws
    -> OffscreenWindow<NSView>
  {
    let conversation = ConversationScreen(
      state: state, composer: ComposerViewState(), draft: ComposerDraft(.local("")),
      showsInspector: .local(false), mode: .local(.chat), actions: ConversationActions(),
      composerActions: ComposerActions(send: {}), extras: extras
    ) { _ in NSTextField(labelWithString: "the terminal surface") }
    let shell = AppShell(
      sidebar: SidebarSamples.empty, selection: .local(.session(state.header.id)),
      searchText: .local(""), actions: SidebarActions(sessions: SessionListActions())
    ) { _, context in conversation.makeView(in: context) }
    let screen = OffscreenWindow(
      shell.makeView(), width: 1_100, height: 700,
      styleMask: [.titled, .resizable, .fullSizeContentView])
    let visible = await screen.waitUntil {
      screen.window.toolbar?.items.contains(where: \.isVisible) == true
    }
    if !visible { screen.close() }
    try #require(visible, "no toolbar item was placed")
    screen.settle()
    return screen
  }
#endif
