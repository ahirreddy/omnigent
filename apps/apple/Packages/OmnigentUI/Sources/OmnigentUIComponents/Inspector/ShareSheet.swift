import OmnigentAuthUI
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Share sheet for general access, workspace files, people grants, link sharing, and mobile QR.
public struct ShareSheet {
  fileprivate let state: ShareViewState
  fileprivate let actions: ShareActions
  fileprivate let done: @MainActor () -> Void
  var copiedDuration: Duration = .seconds(2)
  /// Creates the share sheet.
  public init(state: ShareViewState, actions: ShareActions, done: @escaping @MainActor () -> Void) {
    (self.state, self.actions, self.done) = (state, actions, done)
  }
  /// Builds the access controls and sharing actions for a session.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = ShareSheetContent(in: context)
    update(view, in: context)
    return view
  }
  /// Updates the displayed permissions, recipients and sharing actions.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? ShareSheetContent)?.show(self, in: context)
  }
}
final class InspectorFormSheet: NativeLayoutView {
  let fields = NativeStack(spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.large))
  let actions = NativeSlot()
  private let heading = NativeSlot()
  override init(frame: CGRect) {
    super.init(frame: frame)
    let body = NativeStack(views: [heading])
    body.append(NativeScrollPane(content: fields), share: 1)
    body.append(contentDivider())
    body.append(actions)
    addSubview(body)
  }
  func title(_ name: String, in ctx: NativeViewContext) {
    heading.content = vCol(
      0, insets: .init(top: Theme.Spacing.large, leading: Theme.Spacing.large),
      [ctx.formHeading(name)])
    attachmentDidChange = { [weak self] _ in
      guard let self else { return }
      heading.isHidden = hostTitle == name
      invalidateMeasurement()
    }
    if contentIsAttached { attachmentDidChange?(true) }
  }
  static func strip() -> NativeStack {
    hRow(
      Theme.Spacing.small,
      insets: .init(horizontal: Theme.Spacing.large, vertical: Theme.Spacing.medium),
      alignment: .center, [])
  }
  static func action(
    _ label: String, id: String, primary: Bool = false, cancel: Bool = false,
    in ctx: NativeViewContext, perform: @escaping @MainActor () -> Void
  ) -> ContentAction {
    let button = ContentAction(label, in: ctx, action: perform).named(id)
    styleAction(button, primary: primary, cancel: cancel, in: ctx)
    return button
  }
  #if os(macOS)
    private var hostTitle: String? { unsafe window?.title }
    private static func styleAction(
      _ button: ContentAction, primary: Bool, cancel: Bool, in ctx: NativeViewContext
    ) {
      (button.isBordered, button.bezelStyle) = (true, .push)
      if primary { button.keyEquivalent = "\r" }
      if cancel { button.keyEquivalent = "\u{1b}" }
    }
    static func commitBar(primary: ContentAction, cancel: ContentAction, busy: Bool) -> NativeView {
      let row = strip()
      row.appendSpace()
      if busy { row.append(inspectorSpinner(compact: true)) }
      row.append(cancel)
      row.append(primary)
      return row
    }
  #else
    private var hostTitle: String? { containingController?.title }
    private static func styleAction(
      _ button: ContentAction, primary: Bool, cancel: Bool, in ctx: NativeViewContext
    ) {
      guard primary else { return }
      button.configuration?.background.backgroundColor = ctx.controlAccent
      button.configuration?.baseForegroundColor = .white
    }
    static func commitBar(primary: ContentAction, cancel: ContentAction, busy: Bool) -> NativeView {
      primary.configuration?.showsActivityIndicator = busy
      let stack = vCol(
        Theme.Spacing.small,
        insets: .init(horizontal: Theme.Spacing.large, vertical: Theme.Spacing.medium), [])
      stack.append(primary, fixed: 44)
      stack.append(cancel, fixed: 44)
      return stack
    }
  #endif
}
private final class ShareSheetContent: NativeLayoutView {
  private let sheet = InspectorFormSheet()
  private let (managed, access, mobile) = (NativeSlot(), NativeSlot(), NativeSlot())
  private let (people, error, grant, add) = (NativeSlot(), NativeSlot(), NativeSlot(), NativeSlot())
  private let (principal, role, copied) = (
    NativeValue<String>.local(""), NativeValue<ShareGrant.Role>.local(.read),
    NativeValue<Bool>.local(false)
  )
  private let field: ContentField
  private var copyTask: Task<Void, Never>?
  init(in ctx: NativeViewContext) {
    field = ContentField("alice@example.com", text: principal, in: ctx)
    super.init(frame: .zero)
    identify("share-sheet")
    sheet.title("Share this session", in: ctx)
    field.field.configureAccessibility(id: "share-add-principal", label: "Add people")
    field.setVerbatim()
    field.setEmailInput()
    let entry = NativeStack.spread(field, [grant, add])
    sheet.fields.setViews([
      managed, access, mobile, ctx.formSection("People", views: [people, entry]), error,
    ])
    addSubview(sheet)
  }
  isolated deinit { copyTask?.cancel() }
  func show(_ input: ShareSheet, in ctx: NativeViewContext) {
    let state = input.state
    managed.display(state.managedBy.map { managedNotice($0, input: input, in: ctx) })
    access.content = sharing(input, in: ctx)
    if let session = state.mobileLink {
      mobile.reuse(
        { ShareMobileContent() },
        { $0.show(session: session, state: state, actions: input.actions, in: ctx) })
      mobile.isHidden = false
    } else {
      mobile.display(nil)
    }
    people.content = grants(input, in: ctx)
    if !state.roles.contains(role.value) { role.value = state.roles.first ?? .read }
    entry(input, in: ctx)
    error.display(
      state.errorMessage.map { text in
        let color = Theme.failure.resolve(in: ctx)
        return ctx.formSection(views: [
          NativeStack.iconRow(
            contentIcon("exclamationmark.triangle.fill", color: color),
            reviewText(text, font: ctx.font(.body), color: color), spacing: Theme.Spacing.small)
        ])
      })
    sheet.actions.content = footer(input, in: ctx)
  }
  private func managedNotice(
    _ automation: String, input: ShareSheet, in ctx: NativeViewContext
  ) -> NativeView {
    let text =
      "Shares added or removed here are replaced with the automation’s list on each run of “\(automation)” and whenever its sharing changes. General access isn’t affected."
    let notice = ctx.formSection(views: [
      contentCaption(
        "Sharing is managed by an automation", symbol: "exclamationmark.triangle.fill", in: ctx,
        color: Theme.warning.resolve(in: ctx)), ctx.muted(text, style: .callout),
    ])
    if let open = input.actions.openManagingAutomation {
      notice.append(
        ContentAction("Open “\(automation)”", in: ctx) {
          input.done()
          open()
        }.named("share-managed-open"))
    }
    return notice.named("share-managed-by-automation")
  }
  private func sharing(_ input: ShareSheet, in ctx: NativeViewContext) -> NativeView {
    let state = input.state
    let intro =
      state.isReadOnlySharing
      ? [
        "This server allows read-only sharing — invite others to view this session.",
        "Please be careful when sharing. Read access will allow for reading of all session outputs.",
      ] : ["Invite others to view or collaborate on this session."]
    let section = ctx.formSection(views: intro.map { ctx.muted($0, style: .body) })
    if let blocked = state.blockedReason {
      section.append(
        contentCaption(
          blocked, symbol: "exclamationmark.triangle", in: ctx,
          color: Theme.warning.resolve(in: ctx)
        ).named("share-blocked"))
    }
    let canEdit =
      ctx.isEnabled && input.actions.setGeneralAccess != nil && state.generalAccessOptions.count > 1
    section.append(
      ctx.setting(\.isEnabled, canEdit).formChoice(
        "General access",
        selection: NativeValue({ state.generalAccess }, { input.actions.setGeneralAccess?($0) }),
        options: state.generalAccessOptions.map { ($0, $0) }, identifier: "share-general-access"))
    if let set = input.actions.setWorkspaceFiles {
      let toggle = ContentToggle(
        "Workspace files", isOn: NativeValue({ state.workspaceFiles }, set),
        identifier: "share-workspace-files", in: ctx)
      section.append(
        vCol(
          Theme.Spacing.tiny,
          [toggle, ctx.formDetail("Let people with view access browse this session's files")]))
    }
    return section
  }
  private func grants(_ input: ShareSheet, in ctx: NativeViewContext) -> NativeView {
    guard !input.state.grants.isEmpty else { return ctx.muted("No grants yet.", style: .body) }
    return vCol(
      Theme.Spacing.small,
      input.state.grants.map { person in
        let id = "share-role-\(person.id)"
        let roleControl: NativeView
        if input.state.roles.count > 1 {
          let picker = roleMenu(person.role, roles: input.state.roles, in: ctx) {
            input.actions.setRole?(person, $0)
          }
          picker.isEnabled = ctx.isEnabled && input.actions.setRole != nil
          roleControl = picker.named(id)
        } else {
          roleControl = ctx.muted(person.role.title, style: .body).named(id)
        }
        let remove = input.actions.removeGrant.map { remove in
          ContentAction("Remove access", symbol: "xmark.circle", iconOnly: true, in: ctx) {
            remove(person)
          }.named("share-remove-\(person.id)")
        }
        return NativeStack.iconRow(
          AuthorAvatar(name: person.principal).makeView(in: ctx),
          contentLabel(person.principal, font: ctx.font(.body)),
          trailing: [roleControl, remove], spacing: Theme.Spacing.small, alignment: .center)
      })
  }
  private func roleMenu(
    _ current: ShareGrant.Role, roles: [ShareGrant.Role], in ctx: NativeViewContext,
    pick: @escaping @MainActor (ShareGrant.Role) -> Void
  ) -> ContentAction {
    let menu = contentMenu(
      current.title, symbol: "chevron.up.chevron.down", iconOnly: false, in: ctx
    ) {
      roles.map { value in
        .action(
          .init(title: value.title, symbol: current == value ? "checkmark" : nil) { pick(value) })
      }
    }
    menu.describeContent("Role, \(current.title)")
    return menu
  }
  private func entry(_ input: ShareSheet, in ctx: NativeViewContext) {
    let enabled = ctx.isEnabled && input.actions.addGrant != nil && input.state.blockedReason == nil
    field.setEditable(enabled)
    let submit: @MainActor () -> Void = { [principal, role] in
      let name = principal.value.trimmed
      guard enabled, !name.isEmpty else { return }
      input.actions.addGrant?(name, role.value)
      principal.value = ""
    }
    field.onSubmit = submit
    grant.content = ObservedContent { [weak self] in
      guard let self else { return nil }
      let role = self.role
      let menu = self.roleMenu(role.value, roles: input.state.roles, in: ctx) { role.value = $0 }
      menu.isEnabled = enabled
      return menu.named("share-add-role")
    }
    add.content = ObservedContent { [principal] in
      let button = ContentAction("Add", in: ctx, action: submit)
      button.isEnabled = enabled && !principal.value.trimmed.isEmpty
      return button.named("share-add")
    }
  }
  private func footer(_ input: ShareSheet, in ctx: NativeViewContext) -> NativeView {
    let row = InspectorFormSheet.strip()
    if let link = input.state.link {
      row.append(
        ObservedContent { [weak self] in
          guard let self else { return nil }
          return ContentAction(
            self.copied.value ? "Copied!" : "Copy link", symbol: "link", in: ctx
          ) { [weak self] in self?.copy(link, duration: input.copiedDuration) }
          .named("share-copy-link")
        })
      let share = ContentAction("Share…", symbol: "square.and.arrow.up", in: ctx) {}
      share.invoke = { [weak share] in share?.shareContent(link.absoluteString) }
      row.append(share.named("share-link"))
    }
    row.appendSpace()
    row.append(
      InspectorFormSheet.action(
        "Done", id: "share-done", primary: true, in: ctx, perform: input.done))
    return row
  }
  private func copy(_ link: URL, duration: Duration) {
    Pasteboard.copy(link.absoluteString)
    copied.value = true
    copyTask?.cancel()
    copyTask = Task { [copied] in
      do { try await Task.sleep(for: Theme.Timing.pause(duration)) } catch { return }
      copied.value = false
    }
  }
}
private final class ShareMobileContent: NativeSlot {
  private struct Code: Equatable {
    let link: URL
    var path: String?
  }
  private let observation = NativeObservation()
  private var (session, state, actions): (URL?, ShareViewState?, ShareActions?) = (nil, nil, nil)
  private var (current, shown): (Code?, Code?) = (nil, nil)
  private var (permission, failed) = (false, false)
  private var (sheet, pending): (NativeSheet?, Task<Void, Never>?) = (nil, nil)
  private var ctx = NativeViewContext()
  override init(frame: CGRect) {
    super.init(frame: frame)
    attachmentDidChange = { [weak self] attached in
      guard !attached else { return }
      self?.stopRequest()
      self?.sheet?.dismiss()
    }
  }
  private var file: Code? { actions?.mobileFile?().map { Code(link: $0.link, path: $0.path) } }
  func show(
    session nextSession: URL, state: ShareViewState, actions: ShareActions,
    in ctx: NativeViewContext
  ) {
    (self.state, self.actions, self.ctx) = (state, actions, ctx)
    if nextSession != session {
      stopRequest()
      sheet?.dismiss()
      session = nextSession
    } else if permission && !state.workspaceFiles, shown?.path != nil {
      sheet?.dismiss()
    }
    permission = state.workspaceFiles
    observation.bind(
      { [weak self] in self?.file },
      update: { [weak self] next in
        guard let self else { return }
        if current != next {
          stopRequest()
          if shown?.path != nil { sheet?.dismiss() }
          current = next
        }
        refresh()
      })
  }
  private func refresh() {
    guard let session, let state, let actions else { return }
    let section = ctx.formSection(views: [
      ContentAction("Open in mobile app", symbol: "qrcode", in: ctx) { [weak self] in
        self?.stopRequest()
        self?.present(Code(link: session))
      }.named("share-mobile")
    ])
    if let file = current {
      let button = ContentAction("Open file in mobile app", symbol: "qrcode.viewfinder", in: ctx) {
        [weak self] in self?.request(file)
      }
      button.isEnabled =
        ctx.isEnabled && actions.prepareMobileFile != nil && pending == nil && !state.isSaving
      section.append(button.named("share-mobile-file"))
      section.append(ctx.formDetail(file.path ?? ""))
      if !state.workspaceFiles, actions.prepareMobileFile != nil {
        section.append(
          ctx.formDetail(
            "Opening this file link turns on workspace browsing for people with session access."))
      }
      if failed, state.errorMessage == nil {
        section.append(
          contentLabel(
            "Workspace file access could not be confirmed. Try opening the file link again.",
            font: ctx.font(.body), color: Theme.failure.resolve(in: ctx)))
      }
    }
    content = section
  }
  private func stopRequest() {
    pending?.cancel()
    (pending, failed) = (nil, false)
  }
  private func request(_ code: Code) {
    guard pending == nil, let prepare = actions?.prepareMobileFile else { return }
    failed = false
    pending = Task { [weak self] in
      let confirmed = await prepare()
      guard !Task.isCancelled, let self else { return }
      pending = nil
      if file == code { if confirmed { present(code) } else { failed = true } }
      refresh()
    }
    refresh()
  }
  private func present(_ code: Code) {
    let anchor = ctx.setting(\.presentationAnchor, self)
    sheet = anchor.presentSheet(
      "Open in mobile app", size: CGSize(width: 360, height: 390), showsDone: false,
      onDismiss: { [weak self] in
        guard let self else { return }
        (self.shown, self.sheet) = (nil, nil)
        self.refresh()
      },
      content: { sheet in
        let tile = QRCodeTile(
          text: code.link.absoluteString,
          label: "QR code to open \(code.path ?? "this session")")
        let body = vCol(
          Theme.Spacing.medium, insets: .init(Theme.Spacing.large), alignment: .center,
          [
            contentLabel(
              "Scan with your phone’s camera to open this \(code.path == nil ? "session" : "file") in Omnigent.",
              font: sheet.font(.body)), SizedContent(tile.makeView(), width: 224, height: 224),
            sheet.formDetail("Existing session permissions apply."),
            InspectorFormSheet.action(
              "Close", id: "share-mobile-close", cancel: true, in: sheet, perform: sheet.dismiss),
          ])
        return NativeScrollPane(content: body, centersShortContent: true)
      })
    if sheet != nil { shown = code }
  }
}
/// Destination-first form for cloning, forking, or recovering a session.
public struct ForkSheet {
  /// Preferred sheet dimensions shared by the session menu and transcript.
  public static let preferredSize = CGSize(width: 512, height: 540)
  fileprivate let state: ForkViewState
  fileprivate let actions: ForkActions
  /// Creates the fork dialog.
  public init(state: ForkViewState, actions: ForkActions) {
    (self.state, self.actions) = (state, actions)
  }
  /// Builds the form for cloning, forking or continuing the session.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    ForkSheetContent(self, in: context)
  }
  /// Refreshes the choices and validation messages in the displayed form.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? ForkSheetContent)?.show(self, in: context)
  }
}
private final class ForkSheetContent: NativeLayoutView {
  private static let sandboxTag = "\u{0}sandbox:"
  private var state: ForkViewState
  private var actions: ForkActions
  private var ctx: NativeViewContext
  @NativeValue private var choices: ForkChoices
  private let expanded = NativeValue<Bool>.local(false)
  private let sheet = InspectorFormSheet()
  private let (setup, host, agent, running) = (
    NativeSlot(), NativeSlot(), NativeSlot(), NativeSlot()
  )
  private let (primaryDirectory, advancedDirectory) = (NativeSlot(), NativeSlot())
  private let (recoveryBranch, advancedBranch) = (NativeSlot(), NativeSlot())
  private let (profile, repositories, directory) = (NativeSlot(), NativeSlot(), NativeSlot())
  private let (recent, browse) = (NativeSlot(), NativeSlot())
  private let (field, titleField, branchField): (ContentField, ContentField, ContentField)
  private let branchRow: NativeStack
  private let (selection, validation) = (NativeObservation(), NativeObservation())
  private var (reported, browser): (ForkSelection?, NativeSheet?) = (nil, nil)
  private var checking = false
  init(_ input: ForkSheet, in ctx: NativeViewContext) {
    (state, actions, self.ctx) = (input.state, input.actions, ctx)
    let binding = NativeValue<ForkChoices>.local(input.state.initialChoices)
    _choices = binding
    field = ContentField("Directory", text: binding.directory, in: ctx)
    titleField = ContentField(state.namePlaceholder, text: binding.title, in: ctx)
    branchField = ContentField("feature/my-branch", text: binding.branch, in: ctx)
    branchRow = vCol(
      Theme.Spacing.small,
      [
        ctx.stackedField("Git worktree (optional)", branchField),
        ctx.formDetail(
          "Enter a new branch name for a separate worktree. Leave blank to use the directory directly."
        ),
      ])
    super.init(frame: .zero)
    identify("fork-sheet")
    let mono = NativeFont.monospaced(size: ctx.font(.body).pointSize)
    for (inputField, id, label) in [
      (field, "fork-directory", "Directory"), (branchField, "fork-branch", "Git worktree branch"),
    ] {
      inputField.field.configureAccessibility(id: id, label: label)
      inputField.setVerbatim()
      inputField.setFont(mono)
    }
    titleField.field.configureAccessibility(id: "fork-title", label: "Name")
    directory.content = ctx.stackedField("Directory", NativeStack.spread(field, [recent, browse]))
    let advancedEntry = vCol(
      Theme.Spacing.medium,
      [ctx.stackedField("Name (optional)", titleField), advancedDirectory, advancedBranch])
    let advanced = contentDisclosure(
      "Advanced settings", identifier: "fork-advanced", expanded: expanded, in: ctx
    ) { advancedEntry }
    sheet.fields.setViews([
      setup, host, primaryDirectory, recoveryBranch, agent, running, profile, repositories,
      contentDivider(), advanced,
    ])
    addSubview(sheet)
    attachmentDidChange = { [weak self] attached in
      guard let self else { return }
      if attached {
        self.reportSelection()
      } else {
        self.reported = nil
        self.actions.disappeared?()
      }
    }
    show(input, in: ctx)
    selection.bind(
      { ChoiceSelection(binding.value) },
      update: { [weak self] _ in
        self?.reportSelection()
        self?.refresh()
      })
  }
  private struct ChoiceSelection: Equatable {
    let destination: ForkSelection
    let model: String?
    let approvalMode: String?
    init(_ choices: ForkChoices) {
      (destination, model, approvalMode) = (choices.selection, choices.model, choices.approvalMode)
    }
  }
  private struct ValidationMessage: Equatable {
    let blocker: String?
    let error: String?
  }
  func show(_ input: ForkSheet, in ctx: NativeViewContext) {
    let changed = state.id != input.state.id
    let waiting =
      state.isLoadingCatalog || (state.options.hosts.isEmpty && !state.options.offersSandbox)
    (state, actions, self.ctx) = (input.state, input.actions, ctx)
    if changed {
      browser?.dismiss()
      (choices, expanded.value, reported) = (state.initialChoices, false, nil)
    } else if waiting, !state.isLoadingCatalog,
      !state.options.hosts.isEmpty || state.options.offersSandbox
    {
      var initial = state.initialChoices
      initial.title = choices.title
      if choices.selection == initial.selection {
        (initial.directory, initial.branch) = (choices.directory, choices.branch)
      }
      choices = initial
    }
    sheet.title(state.title, in: ctx)
    reportSelection()
    refresh()
  }
  private func reportSelection() {
    guard contentIsAttached, !state.isLoadingCatalog, !state.isForking else { return }
    let next = choices.selection
    guard next != reported else { return }
    let differentHost =
      reported?.hostID != next.hostID || reported?.isSandbox != next.isSandbox
      || reported?.provider != next.provider
    if differentHost { browser?.dismiss() }
    reported = next
    actions.selectionChanged?(next)
    if next.isSandbox && differentHost { actions.sandboxSelected?(next.provider) }
  }
  private var startsInDirectory: Bool { state.needsDestination && !choices.isSandbox }
  private var primaryDir: Bool {
    state.kind == .anotherDirectory || choices.hostID != state.options.sourceHostID
      || state.directory.isEmpty
  }
  private func move(
    _ view: NativeView, to active: NativeSlot, clearing other: NativeSlot, hidden: Bool
  ) {
    other.display(nil)
    (active.content, active.isHidden) = (view, hidden)
  }
  private func refresh() {
    var enabled = ctx.setting(\.presentationAnchor, self)
    enabled.isEnabled = ctx.isEnabled && !state.isForking && !state.isLoadingCatalog
    let recovery = state.kind == .anotherDirectory
    setup.display(
      recovery
        ? enabled.formDetail(
          "Choose an existing directory for the copy. Files from the missing workspace won’t be restored."
        ).named("fork-another-directory-description") : nil)
    let binding = $choices
    agent.content = enabled.formChoice(
      "Agent", selection: NativeValue({ binding.value.agentID }, { binding.value.selectAgent($0) }),
      options: state.agents.map { ($0.id, $0.name) }, identifier: "fork-agent", stacked: true)
    host.display(hostChoice(in: enabled))
    for inputField in [field, titleField, branchField] { inputField.setEditable(enabled.isEnabled) }
    directory.isHidden = !startsInDirectory
    move(
      directory, to: primaryDir ? primaryDirectory : advancedDirectory,
      clearing: primaryDir ? advancedDirectory : primaryDirectory, hidden: directory.isHidden)
    move(
      branchRow, to: recovery ? recoveryBranch : advancedBranch,
      clearing: recovery ? advancedBranch : recoveryBranch, hidden: !startsInDirectory)
    running.display(runConfiguration(in: enabled))
    refreshSandbox(in: enabled)
    if startsInDirectory { directoryActions(in: enabled) }
    if state.rejectedDirectory == choices.directory && !primaryDir { expanded.value = true }
    invalidateMeasurement()
    validation.bind(
      { [weak self] in self?.validationMessage },
      update: { [weak self] message in if let message { self?.feedback(message) } })
  }
  private func refreshSandbox(in enabled: NativeViewContext) {
    if choices.isSandbox, let profiles = state.options.profiles, let actions = actions.profiles {
      profile.display(
        enabled.stackedField(
          "Sandbox profile",
          SandboxProfilePicker(state: profiles, actions: actions).makeView(in: enabled)))
    } else {
      profile.display(nil)
    }
    if choices.isSandbox && state.options.isCheckingBranches {
      repositories.display(
        contentCaption("Checking current branches…", symbol: "arrow.triangle.branch", in: enabled))
    } else if choices.isSandbox, let repoActions = actions.repositories {
      let editor = SandboxRepositoriesEditor(
        state: state.options.repositories, actions: repoActions)
      repositories.mountOrUpdate(
        keeping: !checking, make: { editor.makeView(in: enabled) },
        update: { editor.update($0, in: enabled) })
      repositories.isHidden = false
    } else {
      repositories.display(nil)
    }
    checking = state.options.isCheckingBranches
  }
  private func hostChoice(in ctx: NativeViewContext) -> NativeView? {
    let options = state.options
    guard state.needsDestination, !options.hosts.isEmpty || options.offersSandbox else {
      return nil
    }
    let sandboxes =
      options.sandboxes.isEmpty
      ? [ForkSandboxOption(provider: nil, label: "New sandbox")] : options.sandboxes
    var rows = options.offersSandbox ? sandboxes.map { (Self.sandboxTag + $0.id, $0.label) } : []
    rows += options.hosts.map {
      ($0.id, $0.unavailableReason == nil ? $0.name : "\($0.name) (unavailable)")
    }
    let unavailable = Set(options.hosts.filter { $0.unavailableReason != nil }.map(\.id))
    let (binding, origDir) = ($choices, state.directory)
    let hostBinding = NativeValue<String>(
      {
        binding.value.isSandbox
          ? Self.sandboxTag + (binding.value.sandboxProvider ?? "") : (binding.value.hostID ?? "")
      },
      { tag in
        var updated = binding.value
        if tag.hasPrefix(Self.sandboxTag) {
          let provider = String(tag.dropFirst(Self.sandboxTag.count))
          updated.selectHost(nil, sandbox: true, provider: provider.isEmpty ? nil : provider)
        } else {
          guard tag != updated.hostID,
            options.hosts.contains(where: { $0.id == tag && $0.unavailableReason == nil })
          else { return }
          updated.selectHost(tag)
          if tag == options.sourceHostID { updated.directory = origDir }
        }
        binding.value = updated
      })
    return ctx.formChoice(
      "Host", selection: hostBinding, options: rows, identifier: "fork-host", stacked: true,
      enabled: { !unavailable.contains($0) })
  }
  private func efforts(for model: String) -> [String] {
    model == "default"
      ? state.options.defaultEfforts
      : (state.options.models.first { $0.id == model }?.supportedReasoningEfforts ?? [])
  }
  private func appendModels(to form: NativeStack, in ctx: NativeViewContext) {
    let options = state.options
    guard options.modelSelection == nil || options.modelSelection == choices.selection else {
      return
    }
    if options.isLoadingModels {
      form.append(ctx.formDetail("Loading models…"))
      return
    }
    if let notice = options.modelNotice { form.append(ctx.formDetail(notice)) }
    let binding = $choices
    let modelBinding = NativeValue<String>(
      { binding.value.model ?? options.selectedModel ?? "default" },
      { [weak self] value in
        var updated = binding.value
        let effort = updated.effort ?? options.selectedEffort ?? "default"
        updated.model = value
        updated.effort = self?.efforts(for: value).contains(effort) == true ? effort : "default"
        binding.value = updated
      })
    let models = options.models.filter { !$0.hidden && $0.id != "default" }
    if !models.isEmpty {
      form.append(
        ctx.formChoice(
          "Model", selection: modelBinding,
          options: [("default", "Default")] + models.map { ($0.id, $0.displayName ?? $0.id) },
          identifier: "fork-model", stacked: true))
    }
    let supported = efforts(for: modelBinding.value).filter { $0 != "default" }
    if !supported.isEmpty {
      let effortBinding = NativeValue<String>(
        { binding.value.effort ?? options.selectedEffort ?? "default" },
        { binding.value.effort = $0 })
      form.append(
        ctx.formChoice(
          "Effort", selection: effortBinding,
          options: [("default", "Default")]
            + supported.map { ($0, ComposerConfiguration.effortLabel($0)) },
          identifier: "fork-effort", stacked: true))
    }
  }
  private func runConfiguration(in ctx: NativeViewContext) -> NativeView? {
    let form = NativeStack(spacing: Theme.Spacing.medium)
    appendModels(to: form, in: ctx)
    let modes = state.options.approvalModes[choices.agentID] ?? []
    if let first = modes.first {
      let source = state.agentID == choices.agentID ? state.options.originalApprovalMode : nil
      let initial = modes.first { $0.id == source } ?? first
      let binding = $choices
      let selection = NativeValue(
        { binding.value.approvalMode ?? initial.id }, { binding.value.approvalMode = $0 })
      let harness = state.agents.first { $0.id == choices.agentID }?.harness?.lowercased() ?? ""
      let title =
        harness.hasPrefix("codex")
        ? "Approval" : (harness.hasPrefix("cursor") ? "Mode" : "Permissions")
      form.append(
        ctx.formChoice(
          title, selection: selection, options: modes.map { ($0.id, $0.label) },
          identifier: "fork-permissions", stacked: true))
      if let mode = modes.first(where: { $0.id == selection.value }) {
        if let detail = mode.detail { form.append(ctx.formDetail(detail)) }
        if mode.risk == .fullAccess {
          let name = state.options.harnessNames[choices.agentID] ?? "the agent"
          let text =
            "Danger: this fork runs \(name) with \(mode.label): no permission prompts and no command sandbox. It can edit any file and run any command without asking."
          form.append(
            contentCaption(
              text, symbol: "exclamationmark.triangle.fill", in: ctx,
              color: Theme.failure.resolve(in: ctx)
            ).named("fork-danger-warning"))
        }
      }
    }
    return form.subviews.isEmpty ? nil : form
  }
  private var validationMessage: ValidationMessage {
    let relevant = state.rejectedDirectory == nil || state.rejectedDirectory == choices.directory
    return ValidationMessage(
      blocker: state.startProblem(choices), error: relevant ? state.errorMessage : nil)
  }
  private func feedback(_ message: ValidationMessage) {
    let status: NativeView?
    if state.isCreating {
      status = ctx.formDetail("Creating the copy… You can close this window and keep working.")
    } else if state.isCheckingDirectory {
      status = ctx.formDetail("Checking the directory…")
    } else if let error = message.error {
      status = contentCaption(
        error, symbol: "exclamationmark.triangle.fill", in: ctx,
        color: Theme.failure.resolve(in: ctx)
      ).named("fork-error")
    } else if let problem = message.blocker,
      !(choices.isSandbox && (state.options.isCheckingBranches || state.options.isLoadingModels))
    {
      status = ctx.formDetail(problem).named("fork-recovery-problem")
    } else {
      status = nil
    }
    let views: [NativeView] =
      status.map {
        [
          vCol(
            0,
            insets: .init(
              top: Theme.Spacing.medium, leading: Theme.Spacing.large, trailing: Theme.Spacing.large
            ), [$0])
        ]
      } ?? []
    sheet.actions.content = vCol(0, views + [bar(problem: message.blocker)])
  }
  private func bar(problem: String?) -> NativeView {
    let cancel = InspectorFormSheet.action(
      state.isCreating ? "Close" : "Cancel", id: "fork-cancel", cancel: true, in: ctx,
      perform: actions.cancel)
    let recovery = state.kind == .anotherDirectory
    let title = recovery ? "Continue" : (state.needsDestination ? "Clone & start" : "Clone")
    let commit = InspectorFormSheet.action(
      title, id: recovery ? "fork-continue" : "fork-clone", primary: true, in: ctx
    ) { [weak self] in
      guard let self, !state.isForking, state.startProblem(choices) == nil else { return }
      var submitted = choices
      submitted.start = state.needsDestination
      actions.forkWith(submitted)
    }
    commit.isEnabled = ctx.isEnabled && !state.isForking && problem == nil
    commit.explain(problem)
    return InspectorFormSheet.commitBar(primary: commit, cancel: cancel, busy: state.isForking)
  }
  private func directoryActions(in ctx: NativeViewContext) {
    recent.isHidden = state.recentDirectories.isEmpty
    if !recent.isHidden {
      recent.content = contentMenu("Recent directories", symbol: "clock", in: ctx) { [weak self] in
        (self?.state.recentDirectories ?? []).map { path in
          .action(.init(title: path) { [weak self] in self?.choices.directory = path })
        }
      }.named("fork-recent-directories")
    }
    browse.isHidden = actions.browse == nil
    guard let load = actions.browse else { return }
    let button = ContentAction("Browse Folders…", symbol: "folder", iconOnly: true, in: ctx) {
      [weak self] in
      guard let self else { return }
      let (host, path) = (self.choices.hostID, self.choices.directory)
      self.browser = ctx.setting(\.presentationAnchor, self).presentSheet(
        "Browse Folders", showsDone: false
      ) { sheet in
        FolderBrowserView(
          initialPath: path.isEmpty ? nil : path, load: { await load(host, $0) },
          choose: { [weak self] chosen in
            self?.choices.directory = chosen
            sheet.dismiss()
          }, cancel: sheet.dismiss
        ).makeView(in: sheet)
      }
    }
    button.explain("Browse the host's folders")
    browse.content = button.named("fork-browse-folders")
  }
}
