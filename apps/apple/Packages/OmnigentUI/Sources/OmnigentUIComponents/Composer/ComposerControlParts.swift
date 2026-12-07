import SwiftUI

/// The composer's controls. The Mac's pill has Add, then Stop, Send and Mic (its other controls
/// are in ``ComposerFooter``). The touch bar's open row: Add, Host and the approval mode on the
/// leading side; the agent, model and effort, and Mic on the trailing side; then Stop and Send.
/// Its collapsed row keeps only Add, a Full access warning, Mic and Send or Stop.
struct ComposerControlParts: View {
  let state: ComposerViewState
  let actions: ComposerActions
  let rules: ComposerSendRules
  let hasDraft: Bool
  let isEditable: Bool
  let canAttach: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.usesPhonePortraitComposer) private var phonePortrait
  @Environment(\.layoutWidth) private var layoutWidth
  @Environment(\.showsModelInSessionToolbar) private var toolbarModel
  @Environment(\.showsApprovalsInSessionToolbar) private var toolbarApprovals
  let layout: ComposerLayoutStyle
  @Binding var isImporting: Bool
  @Binding var isPickingPhotos: Bool
  @Binding var isExpanded: Bool
  let loadProviders: ([NSItemProvider]) -> Void
  let perform: (ComposerSendIntent) -> Void
  /// Mic: the host's dictation, else the system's (speech recognition on touch).
  var pillDictate: (@MainActor () -> Void)?
  /// Shows the send chord beside Send, as the web's New Agent panel does.
  var showsSendChord = false

  /// The touch bar's open row; the model name takes the free width and truncates first. The
  /// host's name (also in the context row) gives way first where the row can't fit it, as on an
  /// iPad mini beside the sidebar, so the row never runs past the composer's edge.
  var body: some View {
    if phonePortrait {
      HStack(spacing: Theme.Spacing.extraSmall) {
        addMenu
        configuration(showsModel: true)
        Spacer(minLength: Theme.Spacing.extraSmall)
        if let hosts = state.hosts, !hosts.isLocked {
          HostChip(hosts: hosts, actions: actions.extras, showsName: false)
        }
        if let modes = state.approvalModes, !toolbarApprovals || modes.selected?.risk == .fullAccess
        {
          ApprovalModeChip(modes: modes, select: actions.extras.selectApprovalMode, isCompact: true)
            .disabled(!isEditable)
        }
        inputActions(showsExpand: layoutWidth == .regular)
      }
    } else {
      ViewThatFits(in: .horizontal) {
        if layoutWidth == .regular { row(showsHostName: true) }
        row(showsHostName: false)
      }
    }
  }

  private func row(showsHostName: Bool) -> some View {
    HStack(spacing: Theme.Spacing.extraSmall) {
      HStack(spacing: Theme.Spacing.extraSmall) { leading(showsHostName: showsHostName) }
        .fixedSize()
      Spacer(minLength: Theme.Spacing.small)
      configuration(showsModel: true)
      inputActions(showsExpand: layoutWidth == .regular)
    }
  }

  /// The Mac pill's leading side: Add.
  @ViewBuilder var pillLeading: some View {
    addMenu.imageScale(.large)
  }

  /// The Mac pill's trailing side: Stop while the agent works, Send, then Mic. Expand keeps its shortcut without a button.
  var pillTrailing: some View {
    inputActions(showsExpand: false, pill: true)
  }

  /// The collapsed bar's leading side: Add only.
  @ViewBuilder var collapsedLeading: some View {
    addMenu
  }

  /// The collapsed bar's trailing side: Full access stays visible as a warning, then Mic, then
  /// Send or Stop.
  @ViewBuilder var collapsedTrailing: some View {
    if !toolbarApprovals, let modes = state.approvalModes, modes.selected?.risk == .fullAccess {
      ApprovalModeChip(modes: modes, select: actions.extras.selectApprovalMode, isCompact: true)
        .disabled(!isEditable)
        .tint(.primary)
    }
    inputActions(showsExpand: false, collapsed: true)
  }

  /// Add: attachments, then the session's side chat, Goal and Plan.
  @ViewBuilder private var addMenu: some View {
    let attaches = state.acceptsAttachments && actions.addAttachments != nil
    let extras = actions.extras
    let offersQueue =
      state.isRunning && state.canQueueWhileRunning && rules.intent != .send
      && (extras.submitToHarness != nil || extras.queueDraft != nil)
    if attaches || extras.newSideChat != nil || extras.setGoal != nil || extras.togglePlan != nil
      || offersQueue
    {
      AddMenu(
        canAttach: attaches && canAttach, extras: extras, chooseFiles: { isImporting = true },
        choosePhotos: { isPickingPhotos = true }, paste: loadProviders,
        queue: offersQueue ? { perform(.queue) } : nil,
        queueEnabled: rules.blockedReason(for: .queue) == nil
      )
      .tint(.secondary)
    }
  }

  @ViewBuilder private func leading(showsHostName: Bool) -> some View {
    addMenu
    // A locked host is already named in the context row.
    if let hosts = state.hosts, !hosts.isLocked {
      HostChip(hosts: hosts, actions: actions.extras, showsName: showsHostName)
        .tint(.secondary)
    }
    if !toolbarApprovals, let modes = state.approvalModes {
      ApprovalModeChip(
        modes: modes, select: actions.extras.selectApprovalMode,
        isCompact: layoutWidth == .compact
      )
      .disabled(!isEditable)
      .tint(.primary)
    }
  }

  @ViewBuilder
  private func configuration(showsModel: Bool) -> some View {
    if !toolbarModel, let configuration = state.configuration {
      ConfigurationMenu(
        configuration: configuration, actions: actions, isCompact: layoutWidth == .compact,
        showsModel: showsModel
      )
      .disabled(!isEditable)
      .tint(.primary)
    }
  }

  private func inputActions(showsExpand: Bool, pill: Bool = false, collapsed: Bool = false)
    -> some View
  {
    #if os(iOS)
      let listening = SpeechDictation.shared.isListening
    #else
      let listening = false
    #endif
    let dictate = pillDictate.map {
      NativeComposerEditorButton(command: .dictate(listening: listening), action: $0)
    }
    let expand: NativeComposerEditorButton? =
      showsExpand || pill
      ? .init(command: .expand(expanded: isExpanded), shortcutOnly: pill) {
        withAnimation(reduceMotion ? nil : Theme.Motion.animation(.snappy)) { isExpanded.toggle() }
      } : nil
    let editor = ComposerEditorActions(
      dictate: dictate, dictateEnabled: isEditable, expand: expand,
      sendChord: pill && showsSendChord
        ? (state.submitWithCommandReturn ? .commandEnter : .enter) : nil,
      beforeSend: !pill, spacing: collapsed ? Theme.Spacing.tiny : Theme.Spacing.extraSmall)
    return ComposerSendControls(
      state: state, rules: rules, hasDraft: hasDraft, perform: perform,
      interrupt: actions.interrupt, editor: editor)
  }
}
