import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif
/// Server settings appear in a split view on Mac and a navigation stack on iOS.
public struct ServerSettingsView: SettingsContent {
  fileprivate let state: ServerSettingsViewState
  fileprivate let selectedServer: NativeValue<String?>
  fileprivate let selectedPane: NativeValue<ServerSettingsPane?>?
  fileprivate let actions: ServerSettingsActions
  fileprivate let leadingSections: NativeView?
  fileprivate let pushPane: (@MainActor (ServerSettingsPane) -> Void)?
  fileprivate let hostedPane: @MainActor (ServerSettingsPane) -> NativeView?
  fileprivate let hostedRevision: Int
  static let paneListWidth: CGFloat = 200
  static let minimumSize = CGSize(width: 440, height: 400)
  /// The host can prepend device settings and supply a pane backed by the app's own stores.
  public init(
    state: ServerSettingsViewState, selectedServer: NativeValue<String?>,
    selectedPane: NativeValue<ServerSettingsPane?>? = nil, actions: ServerSettingsActions,
    leadingSections: NativeView? = nil, pushPane: (@MainActor (ServerSettingsPane) -> Void)? = nil,
    hostedRevision: Int = 0,
    hostedPane: @escaping @MainActor (ServerSettingsPane) -> NativeView? = { _ in nil }
  ) {
    (self.state, self.selectedServer, self.selectedPane, self.actions) = (state, selectedServer, selectedPane, actions)
    (self.leadingSections, self.pushPane, self.hostedPane, self.hostedRevision) = (
      leadingSections, pushPane, hostedPane, hostedRevision
    )
  }
  /// Builds the navigation list for this server's settings.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let list = ServerSettingsList(frame: .zero)
    list.apply(self, in: context)
    return list
  }
  /// Refreshes the server settings list and its actions.
  public func update(_ view: NativeView, in context: NativeViewContext) { (view as? ServerSettingsList)?.apply(self, in: context) }
  /// A pushed or embedded pane with its own loading and error presentation.
  public func makePane(_ pane: ServerSettingsPane, in context: NativeViewContext) -> NativeView {
    let detail = ServerSettingsDetail(frame: .zero)
    detail.apply(self, pane: pane, in: context)
    return detail
  }
  /// Applies the selected pane and latest server state to an existing detail view.
  public func updatePane(_ pane: ServerSettingsPane, view: NativeView, in context: NativeViewContext) {
    (view as? ServerSettingsDetail)?.apply(self, pane: pane, in: context)
  }
  fileprivate func form(_ pane: ServerSettingsPane?) -> (any SettingsPane)? {
    switch pane {
    case .account: AccountSettingsPane(account: state.account, actions: actions)
    case .git: GitSettingsPane(archiveWorktreeCleanup: state.archiveWorktreeCleanup)
    case .sessions: SessionTitleInstructionsPane(state: state.titleInstructions, actions: actions)
    case .advisor: AdvisorSettingsPane(state: state.advisor, actions: actions.advisor)
    default: nil
    }
  }
  fileprivate func fallback(_ pane: ServerSettingsPane?, in ctx: NativeViewContext) -> NativeView {
    let message =
      pane.map { "\($0.title) is available when connected online to this server." }
      ?? "Sign in to a server to see its settings."
    return NativeStack(insets: ContentInsets(24), alignment: .center, views: [ctx.formDetail(message)])
  }
}
private final class ServerSettingsList: NativeSlot {
  private let selection = NativeObservation()
  func apply(_ source: ServerSettingsView, in ctx: NativeViewContext) {
    identify("server-settings")
    applyPlatform(source, in: ctx.setting(\.presentationAnchor, self))
  }
  #if os(macOS)
    private let localPane = NativeValue<ServerSettingsPane?>.local(nil)
    private let detail = ServerSettingsDetail(frame: .zero)
    private var navigation: ServerNavigationColumn?
    private func applyPlatform(_ source: ServerSettingsView, in values: NativeViewContext) {
      let selected = source.selectedPane ?? localPane
      selection.bind({ [source.selectedServer.value, selected.value?.rawValue] }, update: { [weak self] _ in
        guard let self else { return }
        let panes = source.state.panes
        let shown = selected.value.flatMap { panes.contains($0) ? $0 : nil } ?? panes.first
        if navigation == nil {
          let column = ServerNavigationColumn(frame: .zero)
          navigation = column
          let split = NativeStack(.horizontal, alignment: .fill)
          split.append(column, fixed: ServerSettingsView.paneListWidth)
          split.append(contentDivider(vertical: true), fixed: 1)
          split.append(detail, share: 1)
          content = split
        }
        navigation?.apply(panes: panes, selectedPane: shown, selectPane: { selected.value = $0 }, servers: source.state.servers, selectedServer: source.selectedServer, in: values)
        detail.apply(source, pane: shown, in: values)
      })
    }
  #else
    private let (leading, rows) = (NativeSlot(), NativeSlot())
    private weak var presented: NativeView?
    private var (presentedPane, loadedServer): (ServerSettingsPane?, String?) = (nil, nil)
    private var didLoad = false
    private func applyPlatform(_ source: ServerSettingsView, in values: NativeViewContext) {
      if content == nil { content = values.scrollPage([leading, rows], spacing: 18) }
      leading.content = source.leadingSections
      selection.bind({ source.selectedServer.value }, update: { [weak self] _ in
        guard let self else { return }
        rows.content = phoneRows(source, in: values)
        if let presented, let presentedPane { source.updatePane(presentedPane, view: presented, in: values) }
        let server = source.selectedServer.value
        guard !didLoad || loadedServer != server else { return }
        (didLoad, loadedServer) = (true, server)
        Task { [weak self] in if self?.loadedServer == server { source.actions.loadServer?() } }
      })
    }
    private func phoneRows(_ source: ServerSettingsView, in ctx: NativeViewContext) -> NativeView {
      let servers = source.state.servers
      return settingsForm(in: ctx) { col in
        var sections: [NativeView] = []
        if servers.count > 1 {
          sections.append(ctx.group([col.choice("Server", identifier: "server-settings-picker", selection: source.selectedServer, choices: servers.map { Optional($0.id) }) { id in
            servers.first { $0.id == id }?.name ?? "Server"
          }]))
        }
        if let error = source.state.errorMessage { sections.append(ctx.errorView(error)) }
        let groups = ServerPaneSections(source.state.panes)
        let name = servers.first { $0.id == source.selectedServer.value }?.name ?? "Server"
        for (title, panes) in [(name as String?, groups.general), ("Customize", groups.customize), ("Admin", groups.admin), (nil, groups.hasArchived ? [.archived] : [])] where !panes.isEmpty {
          sections.append(ctx.group(title, panes.map { pane in
            ctx.listLink(pane.title, symbol: pane.systemImage, id: "server-settings-pane-\(pane.rawValue)", iconSize: 24) { [weak self] in
              if let push = source.pushPane { push(pane) } else {
                ctx.presentSheet(pane.title) { sheet in
                  let view = source.makePane(pane, in: sheet)
                  self?.presentedPane = pane
                  self?.presented = view
                  return view
                }
              }
            }
          }))
        }
        return sections
      }
    }
  #endif
}
private final class ServerSettingsDetail: NativeSlot {
  private struct Key: Equatable {
    let server, user: String?
    let pane: ServerSettingsPane?
    let hostedRevision: Int
  }
  private var (key, load): (Key?, Task<Void, Never>?) = (nil, nil)
  private var hosted = false
  private var reveal: NativeSettingsReveal?
  private let (page, error) = (NativeSlot(), NativeSlot())
  private let (loading, shield) = (LoadingCaptionView(title: "Loading…"), NativeView(frame: .zero))
  deinit { load?.cancel() }
  func apply(_ source: ServerSettingsView, pane: ServerSettingsPane?, in ctx: NativeViewContext) {
    let next = Key(
      server: source.selectedServer.value, user: source.state.account?.userID, pane: pane,
      hostedRevision: source.hostedRevision)
    let (changed, reload) = (next != key, next.pane != key?.pane || next.server != key?.server || key == nil)
    key = next
    var values = ctx.setting(\.presentationAnchor, self)
    prepareReveal(&values)
    if changed {
      identify(pane.map { "server-settings-\($0.rawValue)" } ?? "server-settings-none")
      page.content = pane.flatMap(source.hostedPane)
      hosted = page.content != nil
      let column = vStack(10, insets: hosted ? .zero : ContentInsets(12), [error, loading])
      if hosted {
        column.append(page, share: 1)
        content = column
      } else {
        column.append(page)
        content = NativeScrollPane(content: column)
      }
    }
    let state = source.state
    if !hosted {
      if let form = source.form(pane) {
        if page.content.map(form.refresh) != true { page.content = form.makeView(in: values) }
      } else { page.content = source.fallback(pane, in: values) }
    }
    (error.content, error.isHidden, loading.isHidden) = (state.errorMessage.map(values.errorView), state.errorMessage == nil, !state.isLoading)
    let busy = state.isSaving && !hosted
    lockPlatform(busy)
    page.setOpacity(busy ? 0.55 : 1)
    invalidateMeasurement()
    if reload {
      load?.cancel()
      if let pane { load = Task { [weak self] in if self != nil, !Task.isCancelled { source.actions.load?(pane) } } }
    }
    finishReveal()
  }
  #if os(macOS)
    private func prepareReveal(_ values: inout NativeViewContext) {}
    private func finishReveal() {}
    private func lockPlatform(_ busy: Bool) {
      if busy {
        if let window = unsafe window, let focused = window.firstResponder as? NSView, focused.isDescendant(of: page) { window.makeFirstResponder(nil) }
        if shield.parentView == nil { addSubview(shield) }
      } else { shield.removeFromSuperview() }
    }
  #else
    private func prepareReveal(_ values: inout NativeViewContext) {
      if reveal == nil, let request = values.settingsRevealRequest {
        reveal = NativeSettingsReveal(request: request)
        reveal?.changed = { [weak self] in self?.finishReveal() }
      }
      reveal?.update(&values)
    }
    private func finishReveal() {
      var ctx = NativeViewContext(view: self)
      reveal?.update(&ctx)
      reveal?.reveal(in: page)
    }
    private func lockPlatform(_ busy: Bool) {
      if busy { page.endEditing(true) }
      page.setInteractionEnabled(!busy)
    }
  #endif
}
struct ServerPaneSections {
  let general, customize, admin: [ServerSettingsPane]
  let hasArchived: Bool
  init(_ panes: [ServerSettingsPane]) {
    let hasCustomize = panes.contains(.customAgents)
    func inCustomize(_ pane: ServerSettingsPane) -> Bool { hasCustomize && (pane == .harnesses || pane == .customAgents) }
    (general, customize, admin, hasArchived) = (
      panes.filter { !$0.isAdmin && $0 != .archived && !inCustomize($0) },
      panes.filter(inCustomize), panes.filter(\.isAdmin), panes.contains(.archived))
  }
}
struct AccountSettingsPane: SettingsPane {
  let account: ServerAccountState?
  let actions: ServerSettingsActions
  static func controls(_ input: NativeValue<Self>, in ctx: NativeViewContext) -> NativeView {
    let identity = ObservedContent {
      guard let account = input.value.account else { return nil }
      let name = vStack(2, [contentLabel(account.userID, font: ctx.font(.body), selectable: true)])
      if account.isAdmin { name.append(ctx.formDetail("Administrator")) }
      let trailing: [NativeView] = input.value.actions.signOut.map { signOut in
        [ContentAction("Sign Out…", in: ctx) {
          ctx.confirm("Sign out of this server?", message: "Windows on this server return to the sign-in screen.", accept: "Sign Out", action: signOut)
        }]
      } ?? []
      return ctx.group("Signed in as", [settingsRow(leading: contentIcon("person.crop.circle"), name, trailing: trailing).named("settings.account.identity")])
    }
    let administration = ObservedContent {
      guard let account = input.value.account, account.offersAdminView else { return nil }
      return ctx.group("Administration", [ctx.switchRow("Admin view", detail: "Turn off to use your normal session access.", id: "settings.account.admin-view", isOn: NativeValue({ account.adminViewOn }, { input.value.actions.setAdminView?($0) }), enabled: input.value.actions.setAdminView != nil)])
    }
    let password = ObservedContent({ input.value.account?.canChangePassword ?? true }, {
      $0 ? ChangePasswordPane.controls(.readOnly { ChangePasswordPane(actions: input.value.actions) }, in: ctx) : nil
    })
    return vStack(16, [identity, administration, password])
  }
}
struct ChangePasswordPane: SettingsPane {
  let actions: ServerSettingsActions
  static func controls(_ input: NativeValue<Self>, in ctx: NativeViewContext) -> NativeView {
    let (current, next, confirmation) = (NativeValue.local(""), NativeValue.local(""), NativeValue.local(""))
    let (changed, busy) = (NativeValue.local(false), NativeValue.local(false))
    let status = ObservedContent {
      if changed.value, current.value.isEmpty, next.value.isEmpty, confirmation.value.isEmpty {
        return contentCaption("Password changed", symbol: "checkmark.circle", in: ctx)
      }
      return !confirmation.value.isEmpty && confirmation.value != next.value ? ctx.formDetail("The new passwords don't match.", color: .systemRed) : nil
    }
    let submit = ctx.submitButton("Change Password", enabled: {
      !current.value.isEmpty && !next.value.isEmpty && next.value == confirmation.value && !busy.value && input.value.actions.changePassword != nil
    }, action: {
      guard let change = input.value.actions.changePassword else { return }
      busy.value = true
      Task { [old = current.value, password = next.value] in
        changed.value = await change(old, password)
        if changed.value { (current.value, next.value, confirmation.value) = ("", "", "") }
        busy.value = false
      }
    })
    return ctx.group("Change password", footer: "Your other sessions and command-line sign-ins are signed out.", [
      ContentField("Current password", text: current, secure: true, in: ctx),
      ContentField("New password", text: next, secure: true, in: ctx),
      ContentField("Confirm new password", text: confirmation, secure: true, in: ctx),
      ctx.bar([submit], leading: status),
    ])
  }
}
/// Device-local Git preferences under the web's keys; the new-session form reads them.
public enum GitPreferences {
  /// Start new sessions in a fresh random worktree (`true`/`false`).
  public static let alwaysUseWorktreeKey = "omnigent:always-use-worktree"
  /// The base branch pre-filled for a new worktree branch.
  public static let defaultBaseBranchKey = "omnigent:default-base-branch"
  /// Remove a session's worktree when it is archived: `true`, `false`, or unset to ask.
  public static let deleteWorktreesOnArchiveKey = "omnigent:delete-worktrees-on-archive"
}
struct GitSettingsPane: SettingsPane {
  let archiveWorktreeCleanup: Bool
  static func controls(_ input: NativeValue<Self>, in ctx: NativeViewContext) -> NativeView {
    let store = ctx.settingsDefaults
    return settingsForm(in: ctx) { col in
      let fresh = col.toggle("Always use a random worktree", detail: "Start new sessions in a fresh randomly named git worktree. A project's own setting overrides this.", identifier: "settings.git.always-use-worktree", isOn: store.setting(GitPreferences.alwaysUseWorktreeKey, default: false))
      let defaultBranch = NativeValue({ store.string(forKey: GitPreferences.defaultBaseBranchKey) ?? "" }, { store.set($0, forKey: GitPreferences.defaultBaseBranchKey) })
      let field = ContentField("e.g. main", text: defaultBranch, in: ctx)
      col.onUpdate { _ in field.bind(defaultBranch) }
      field.field.configureAccessibility(label: "Default base branch")
      let branch = ContentPair(ctx.caption("Default base branch", detail: "Pre-filled as the base when you name a new worktree branch."), SizedContent(field, width: 180))
      let deletion = NativeValue({ store.string(forKey: GitPreferences.deleteWorktreesOnArchiveKey) ?? "" }, { store.set($0, forKey: GitPreferences.deleteWorktreesOnArchiveKey) })
      let option = col.choice("When archiving a worktree session", detail: "Deleting removes uncommitted changes. The branch is kept.", identifier: "settings.git.archive", selection: deletion, choices: ["", "true", "false"]) {
        $0 == "true" ? "Delete the worktree" : $0 == "false" ? "Keep the worktree" : "Ask each time"
      }
      return [ObservedContent({ input.value.archiveWorktreeCleanup }, {
        ctx.group("Worktrees", footer: "Saved on this \(SettingsDevice.name).", $0 ? [fresh, branch, option] : [fresh, branch])
      })]
    }
  }
}
struct AdvisorSettingsPane: SettingsPane {
  let state: AdvisorViewState?
  let actions: AdvisorActions
  static func controls(_ input: NativeValue<Self>, in ctx: NativeViewContext) -> NativeView { ObservedContent { input.value.switchSection(in: ctx) } }
  private func switchSection(in ctx: NativeViewContext) -> NativeView {
    var rows: [NativeView] = []
    switch state?.settings ?? .loading {
    case .loading: rows.append(LoadingCaptionView(title: "Loading…"))
    case .failed: rows.append(advisorFailure("Couldn’t load Omni Advisor settings.", retry: actions.retry, in: ctx))
    case .ready(let settings):
      let explanation: LocalizedStringResource =
        settings.workspaceEnabled
        ? "Omni Advisor reads your recent sessions on a schedule and posts follow-ups, related information, and reminders to your Inbox."
        : "An admin turned Omni Advisor off for this workspace."
      rows.append(ctx.switchRow(
        "Omni Advisor", detail: explanation, id: "settings.advisor-switch",
        isOn: NativeValue({ settings.showsOn }, { actions.setEnabled?($0) }),
        enabled: settings.workspaceEnabled && state?.isSavingSwitch != true && actions.setEnabled != nil))
    }
    if let error = state?.switchError { rows.append(ctx.errorView(error)) }
    return ctx.group(rows)
  }
}
private func advisorFailure(_ error: String, retry: (@MainActor () -> Void)?, in ctx: NativeViewContext) -> NativeView {
  let message = ctx.errorView(error)
  return retry.map { ContentPair(message, ContentAction("Retry", in: ctx, action: $0)) } ?? message
}
/// The caller's saved guidance for automatic session titles, as the server reports it.
nonisolated public enum TitleInstructionsState: Hashable, Sendable {
  case loading, failed
  case ready(saved: String, maxChars: Int)
  /// Unicode scalar length of `draft` once trimmed.
  public static func length(of draft: String) -> Int { draft.trimmed.unicodeScalars.count }
}
struct SessionTitleInstructionsPane: SettingsPane {
  let state: TitleInstructionsState
  let actions: ServerSettingsActions
  static func controls(_ input: NativeValue<Self>, in ctx: NativeViewContext) -> NativeView {
    let (draft, saving, notice) = (NativeValue.local(""), NativeValue.local(false), NativeValue<String?>.local(nil))
    return settingsForm(in: ctx) { col in
      let editor = ContentField("e.g. Start every title with the ticket id, like OMNI-123.", text: draft, lines: 6...14, in: ctx)
      editor.configureAccessibility(id: "settings.session-title-instructions", label: "Title instructions")
      var loaded: TitleInstructionsState?
      col.onUpdate { env in
        let state = input.value.state
        if case .ready(let saved, _) = state {
          if loaded != state { draft.value = saved }
          editor.setEditable(env.isEnabled && !saving.value)
        } else { editor.setEditable(false) }
        loaded = state
      }
      let buttons = ObservedContent {
        let pane = input.value
        return pane.commands(draft.value, saving: saving.value, in: ctx) { instructions in
          guard !saving.value, let save = pane.actions.saveTitleInstructions else { return }
          (saving.value, notice.value) = (true, nil)
          Task {
            let saved = await save(instructions)
            saving.value = false
            if saved { notice.value = instructions == nil ? "Title instructions cleared" : "Title instructions saved" }
          }
        }
      }
      let footer = vStack(8, [buttons, ObservedContent { notice.value.map { ctx.formDetail($0) } }])
      return [ctx.group("Title instructions", footer: "Guidance for automatic session titles, such as a format, language or prefix. Leave blank to use the server's title instructions, or the default prompt.", [editor, footer])]
    }
  }
  private func commands(_ draft: String, saving: Bool, in ctx: NativeViewContext, persist: @escaping (String?) -> Void) -> NativeView {
    let prefix = "settings.session-title-instructions."
    var (buttons, status, tooLong): ([NativeView], String, Bool) = ([], "Loading…", false)
    switch state {
    case .failed:
      status = "Couldn't load your title instructions."
      if let retry = actions.load { buttons.append(ctx.actionButton("Retry", id: prefix + "retry") { retry(.sessions) }) }
    case .loading: break
    case .ready(let saved, let limit):
      let (trimmed, count) = (draft.trimmed, TitleInstructionsState.length(of: draft))
      let (dirty, canSave) = (saved != trimmed, !saving && actions.saveTitleInstructions != nil)
      tooLong = count > limit
      status = "\(count) / \(limit) characters" + (tooLong ? " — shorten to save" : "")
      if !saved.isEmpty { buttons.append(ctx.actionButton("Clear", id: prefix + "clear", enabled: canSave && !dirty) { persist(nil) }) }
      buttons.append(ctx.actionButton(saving ? "Saving…" : "Save", id: prefix + "save", enabled: canSave && dirty && !tooLong) { persist(trimmed.nilIfEmpty) })
    }
    return ctx.bar(buttons, leading: ctx.formDetail(status, color: tooLong ? .systemRed : .secondaryText).named(prefix + "status"))
  }
}
/// One harness in the import review.
nonisolated public struct ImportReviewHarnessState: Hashable, Sendable, Identifiable {
  /// The harness (`claude-native`).
  public var id: String
  /// Display label (e.g. "Claude Code").
  public var label: String
  /// Credential source, or `nil` when none is detected.
  public var credential: String?
  /// Detected MCP servers.
  public var mcpServers: [String]
  /// Detected skills.
  public var skills: [String]
  /// Detected plugins.
  public var plugins: [String]
  /// Read notices explaining missing items.
  public var notices: [String]
  /// Creates a harness.
  public init(id: String, label: String, credential: String?, mcpServers: [String], skills: [String], plugins: [String], notices: [String] = []) {
    (self.id, self.label, self.credential, self.mcpServers, self.skills, self.plugins, self.notices) = (id, label, credential, mcpServers, skills, plugins, notices)
  }
}
/// Where the import review stands.
nonisolated public enum ImportReviewPhase: Hashable, Sendable {
  case connecting, checking
  case loaded(hostName: String, harnesses: [ImportReviewHarnessState])
  case failed(String)
}
/// Read-only review of credentials, MCP servers, skills, and plugins carried over from a host.
public struct ImportReviewView: SettingsContent {
  private let phase: ImportReviewPhase
  private let seeMore: (() -> Void)?
  private let confirm: () -> Void
  /// Creates the host import review view.
  public init(phase: ImportReviewPhase, seeMore: (() -> Void)?, confirm: @escaping () -> Void) { (self.phase, self.seeMore, self.confirm) = (phase, seeMore, confirm) }
  /// Builds the review controls for the pending import.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    hostForm { input in
      let tab = NativeValue<String?>.local(nil)
      let column = NativeStack(spacing: 14, insets: ContentInsets(16))
      column.identify("import-review")
      column.append(context.formHeading("Your setup is ready"))
      column.append(ObservedContent({ input.value.phase }, { Self.content($0, tab: tab, in: context) }), share: 1)
      let more = ObservedContent({ input.value.seeMore != nil }, { $0 ? ContentAction("See More", in: context) { input.value.seeMore?() } : nil })
      let close = context.submitButton("Confirm", id: "import-review-confirm", primary: true) { input.value.confirm() }
      column.append(context.bar([close], leading: more))
      return column
    }
  }
  /// Refreshes review decisions while retaining the selected tab.
  public func update(_ view: NativeView, in context: NativeViewContext) { refreshForm(view) }
  private static func content(_ phase: ImportReviewPhase, tab: NativeValue<String?>, in context: NativeViewContext) -> NativeView {
    switch phase {
    case .connecting: return LoadingCaptionView(title: "Connecting this Mac…")
    case .checking: return LoadingCaptionView(title: "Checking your harnesses…")
    case .failed(let message): return vStack(10, [context.formHeading("Couldn’t Read Your Harnesses"), context.errorView(message)])
    case .loaded(let host, let harnesses):
      guard let first = harnesses.first else { return contentCaption("Nothing to import from your harnesses", symbol: "tray", in: context) }
      let shown = NativeValue({ harnesses.first { $0.id == tab.value } ?? first }, { tab.value = $0.id })
      let form = settingsForm(in: context) { col in
        var rows: [NativeView] = [context.formDetail("Found in your harnesses\(host.isEmpty ? "" : " on \(host)"). These carry over automatically.")]
        if harnesses.count > 1 {
          rows.append(col.choice("Harness", identifier: "import-review-harness", selection: shown, segmented: true, choices: harnesses, title: \.label))
        }
        rows.append(ObservedContent({ shown.value }, { harness($0, in: context) }))
        return rows
      }
      return NativeScrollPane(content: form)
    }
  }
  private static func harness(_ harness: ImportReviewHarnessState, in context: NativeViewContext) -> NativeView {
    var views: [NativeView] = []
    if let credential = harness.credential { views.append(context.group("Credential", [ContentPair(context.caption(credential), context.noticeView("Detected"))])) }
    if harness.mcpServers.isEmpty && harness.skills.isEmpty && harness.plugins.isEmpty { views.append(context.formDetail("No MCPs, skills, or plugins detected")) }
    for (title, items, symbol) in [
      ("MCPs", harness.mcpServers, "server.rack"), ("Skills", harness.skills, "wand.and.stars"),
      ("Plugins", harness.plugins, "puzzlepiece.extension"), (nil as String?, harness.notices, "exclamationmark.triangle"),
    ] where !items.isEmpty {
      views.append(context.group(title.map { "\($0) · \(items.count)" }, items.map { contentCaption($0, symbol: symbol, in: context) }))
    }
    return vStack(16, views)
  }
}
