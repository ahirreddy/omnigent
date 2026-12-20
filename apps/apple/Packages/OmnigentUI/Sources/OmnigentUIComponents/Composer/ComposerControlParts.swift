import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct ComposerControlParts {
  let state: ComposerViewState
  let actions: ComposerActions
  let rules: ComposerSendRules
  let hasDraft: Bool
  let isEditable: Bool
  let canAttach: Bool
  let layout: ComposerLayoutStyle
  @NativeValue var isImporting: Bool
  @NativeValue var isPickingPhotos: Bool
  @NativeValue var isExpanded: Bool
  let loadProviders: ([NSItemProvider]) -> Void
  let perform: (ComposerSendIntent) -> Void
  /// Mic: the host's dictation, else the system's (speech recognition on touch).
  var pillDictate: (@MainActor () -> Void)?
  /// Shows the send chord beside Send, as the web's New Agent panel does.
  var showsSendChord = false

  var addMenu: AddMenu? {
    let attaches = state.acceptsAttachments && actions.addAttachments != nil
    let extras = actions.extras
    let offersQueue =
      state.isRunning && state.canQueueWhileRunning && rules.intent != .send
      && (extras.submitToHarness != nil || extras.queueDraft != nil)
    guard
      attaches || extras.newSideChat != nil || extras.setGoal != nil || extras.togglePlan != nil
        || extras.runWorkflow != nil || offersQueue
    else { return nil }
    return AddMenu(
      canAttach: attaches && canAttach, extras: extras, chooseFiles: { isImporting = true },
      choosePhotos: { isPickingPhotos = true }, paste: loadProviders,
      queue: offersQueue ? { perform(.queue) } : nil,
      queueEnabled: rules.blockedReason(for: .queue) == nil
    )
  }

  func approvals(in context: NativeViewContext, collapsed: Bool) -> NativeApprovalMenu? {
    guard let modes = state.approvalModes else { return nil }
    let fullAccess = modes.selected?.risk == .fullAccess
    if collapsed && !fullAccess { return nil }
    if context.showsApprovalsInSessionToolbar && !(context.usesPhonePortraitComposer && fullAccess)
    {
      return nil
    }
    let compact = collapsed || context.usesPhonePortraitComposer || context.layoutWidth == .compact
    return NativeApprovalMenu(
      modes: modes, style: .touch(compact: compact), select: actions.extras.selectApprovalMode)
  }

  func inputActions(
    pill: Bool, collapsed: Bool, startCard: Bool = false, in context: NativeViewContext
  )
    -> ComposerActionGroup
  {
    let showsExpand = !collapsed && context.layoutWidth == .regular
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
        isExpanded.toggle()
      } : nil
    let editor = ComposerEditorActions(
      dictate: dictate, dictateEnabled: isEditable, expand: expand,
      sendChord: pill && showsSendChord
        ? (state.submitWithCommandReturn ? .commandEnter : .enter) : nil,
      beforeSend: !pill || startCard,
      spacing: collapsed ? Theme.Spacing.tiny : Theme.Spacing.extraSmall)
    return ComposerSendControls(
      state: state, rules: rules, hasDraft: hasDraft, perform: perform,
      interrupt: actions.interrupt, editor: editor
    ).group(in: context)
  }
}

/// The menu providers follow the latest draft and actions. Only a change to which controls
/// are shown, their positions, or their appearance requires rearranging the row.
final class ComposerInputButtons {
  private let group = NativeSlot(frame: .zero)
  private let approval = NativeSlot(frame: .zero)
  private let menus = ComposerMenuBindings()
  private var add: AddMenu?
  private var layout: Layout?
  let lower = NativeSlot(frame: .zero)
  let startFooter = NativeSlot(frame: .zero)

  private struct Layout: Equatable {
    let style: ComposerBarStyle
    let configuration: ComposerConfiguration?
    let hosts: ComposerHosts?
    let options: ComposerMenuBindings.Options?
    let palette: CLIPalette?
    let hasAdd: Bool
    let hasApproval: Bool
    let editable: Bool
    let collapsed: Bool
    let startCard: Bool
  }

  func apply(
    _ parts: ComposerControlParts, to pill: ComposerPillLayout,
    editing: ComposerEditing, folded: Bool, active: Bool
  ) {
    let context = editing.context
    let cli = editing.input.isCLI
    let touch = parts.layout == .touch
    let single = folded && !context.usesPhonePortraitComposer
    let expanded = touch && !single && !cli
    if touch || !cli {
      group.mount(
        parts.inputActions(
          pill: !touch, collapsed: single || cli, startCard: editing.input.isStartCard, in: context),
        in: context)
    }
    let modes = touch ? parts.approvals(in: context, collapsed: !expanded) : nil
    if let modes {
      approval.mount(
        modes, in: context.setting(\.isEnabled, parts.isEditable && modes.select != nil))
    } else {
      approval.content = nil
    }
    menus.update(parts.actions)
    // Keep the CLI editor stationary as the pointer enters and leaves its band.
    add = parts.addMenu
    pill.trailing.isHidden = cli && !touch && !active
    let next = Layout(
      style: ComposerBarStyle(context),
      configuration: expanded ? parts.state.configuration : nil,
      hosts: expanded ? parts.state.hosts : nil,
      options: expanded ? .init(parts.actions) : nil,
      palette: cli ? context.cliPalette : nil,
      hasAdd: add != nil, hasApproval: modes != nil, editable: parts.isEditable, collapsed: single,
      startCard: editing.input.isStartCard)
    guard next != layout else { return }
    layout = next
    pill.leading.content = nil
    pill.trailing.content = nil
    lower.content = nil
    lower.isHidden = !expanded && !next.startCard
    if next.startCard {
      let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .end)
      if next.hasAdd {
        row.append(SizedContent(addButton(in: context), height: ComposerPillMetrics.button))
      }
      row.append(startFooter, share: 1)
      row.append(group)
      lower.content = row.named("new-session-actions")
      return
    }
    if expanded {
      lower.content = expandedRow(next, in: context)
      return
    }
    placeControls(next, in: pill, context: context)
  }

  private func placeControls(
    _ next: Layout, in pill: ComposerPillLayout, context: NativeViewContext
  ) {
    let touch = next.style.layout == .touch
    if !touch && next.palette == nil {
      if next.hasAdd { pill.leading.content = addButton(in: context) }
      pill.trailing.content = group
      return
    }
    let line = NativeStack(.horizontal, spacing: Theme.Spacing.tiny)
    if let palette = next.palette {
      pill.leading.content = context.cliMarker("›", color: palette.prompt)
      if next.hasAdd { line.append(addButton(in: context)) }
    } else if next.hasAdd {
      pill.leading.content = addButton(in: context)
    }
    if next.hasApproval { line.append(approval) }
    if touch { line.append(group) }
    pill.trailing.content = line
  }

  private func addButton(in context: NativeViewContext) -> NativeView {
    AddMenu.makeView(in: context) { [weak self] in self?.add }
  }

  private func expandedRow(_ layout: Layout, in context: NativeViewContext) -> NativeView {
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall, alignment: .center)
    let portrait = context.usesPhonePortraitComposer
    let compact = context.layoutWidth == .compact
    let actions = menus.forwarded
    let configuration =
      context.showsModelInSessionToolbar
      ? nil
      : layout.configuration.map {
        ConfigurationMenu(configuration: $0, actions: actions, isCompact: compact)
          .makeView(in: context.setting(\.isEnabled, layout.editable))
      }
    if layout.hasAdd { row.append(addButton(in: context)) }
    if portrait, let configuration { row.append(configuration, share: 1) }
    if let hosts = layout.hosts, !hosts.isLocked {
      row.append(
        HostChip(hosts: hosts, actions: actions.extras, showsName: !portrait && !compact)
          .makeView(in: context))
    }
    if layout.hasApproval { row.append(approval) }
    if !portrait, let configuration {
      row.append(configuration, share: 1)
    } else if configuration == nil {
      row.appendSpace()
    }
    row.append(group)
    return row
  }
}
