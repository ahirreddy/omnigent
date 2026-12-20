import OmnigentPlatform

extension NativeViewContext {
  var isShownTabPane: Bool { isActiveTabPane && !isTabContentHidden }

  var publishConversationToolbar: (@MainActor (ConversationToolbarItems?) -> Void)? {
    get { self[ToolbarPublication.self] }
    set { self[ToolbarPublication.self] = newValue }
  }

  private enum ToolbarPublication: NativeContextKey {
    static let defaultValue: (@MainActor (ConversationToolbarItems?) -> Void)? = nil
  }

  mutating func setComposerLayout(for items: ConversationToolbarItems?) {
    #if os(iOS)
      usesPhonePortraitComposer =
        !usesCompactHeightComposer && items?.hasHinge == true
        && items?.usesVerticalSessionToolbar == false
      showsModelInSessionToolbar =
        isActiveTabPane && items?.usesVerticalSessionToolbar == true
        && items?.harnessMenus?.offersModel == true
      showsApprovalsInSessionToolbar = isActiveTabPane && items?.harnessMenus?.approval != nil
    #endif
  }
}

struct ActivePaneCommands {
  let commands: SessionCommandActions
  let commandReturn: CommandReturnArbitration
  let relay: FocusedActionsRelay<SessionCommandActions>

  func publish(in context: NativeViewContext) {
    guard context.isShownTabPane else {
      _ = relay.publish(nil)
      return
    }
    var output = context
    output.sessionCommands = relay.publish(resolved)
    output.workspaceCommands?(output)
  }

  /// Send Message while it is offered; otherwise the request's Approve may own the key.
  private var resolved: SessionCommandActions {
    var commands = commands
    let arbitration = commandReturn
    if !arbitration.offersSend {
      commands.send = nil
    } else if let send = commands.send {
      // Checked when chosen: an empty draft is not sent.
      commands.send = { if arbitration.canSend { send() } }
    }
    commands.approveOwnsCommandReturn = arbitration.owner == .approve
    return commands
  }
}
