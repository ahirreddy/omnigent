public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// "Share this session": general access, workspace files, people with Read or Edit, Copy link,
/// the system share menu, and Done.
public struct ShareSheet {
  fileprivate let state: ShareViewState
  fileprivate let actions: ShareActions
  fileprivate let done: @MainActor () -> Void

  /// How long "Copied!" shows.
  var copiedDuration: Duration = .seconds(2)

  /// Creates the sheet.
  /// - Parameters:
  ///   - state: Access and grants.
  ///   - actions: Changes.
  ///   - done: Close.
  public init(state: ShareViewState, actions: ShareActions, done: @escaping @MainActor () -> Void) {
    self.state = state
    self.actions = actions
    self.done = done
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

/// The enclosing native sheet supplies its title. Keep one action strip outside the scroller.
final class InspectorFormSheet: NativeLayoutView {
  let fields = NativeStack(spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.large))
  let actions = NativeSlot()
  private let heading = NativeSlot()

  override init(frame: CGRect) {
    super.init(frame: frame)
    let body = NativeStack()
    body.append(heading)
    body.append(NativeScrollPane(content: fields), share: 1)
    body.append(contentDivider())
    body.append(actions)
    addSubview(body)
  }

  func title(_ name: String, in context: NativeViewContext) {
    let label = context.formHeading(name)
    heading.content = NativeStack(
      insets: .init(top: Theme.Spacing.large, leading: Theme.Spacing.large),
      views: [label])
    attachmentDidChange = { [weak self] _ in
      guard let self else { return }
      #if os(macOS)
        heading.isHidden = unsafe window?.title == name
      #else
        heading.isHidden = containingController?.title == name
      #endif
      invalidateMeasurement()
    }
    if contentIsAttached { attachmentDidChange?(true) }
  }

  static func strip() -> NativeStack {
    NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(horizontal: Theme.Spacing.large, vertical: Theme.Spacing.medium),
      alignment: .center)
  }

  static func action(
    _ label: String, id: String, primary: Bool = false, cancel: Bool = false,
    in context: NativeViewContext, perform: @escaping @MainActor () -> Void
  ) -> ContentAction {
    let button = ContentAction(label, in: context, action: perform).named(id)
    #if os(macOS)
      button.isBordered = true
      button.bezelStyle = .push
      if primary { button.keyEquivalent = "\r" }
      if cancel { button.keyEquivalent = "\u{1b}" }
    #else
      if primary {
        button.configuration?.background.backgroundColor = context.controlAccent
        button.configuration?.baseForegroundColor = .white
      }
    #endif
    return button
  }
}

private final class ShareSheetContent: NativeLayoutView {
  private let sheet = InspectorFormSheet(frame: .zero)
  private let managed = NativeSlot()
  private let access = NativeSlot()
  private let mobile = NativeSlot()
  private let people = NativeSlot()
  private let error = NativeSlot()
  private let principal = NativeValue<String>.local("")
  private let role = NativeValue<ShareGrant.Role>.local(.read)
  private let copied = NativeValue<Bool>.local(false)
  private var copyTask: Task<Void, Never>?
  private let field: ContentField
  private let grant = NativeSlot()
  private let add = NativeSlot()

  init(in context: NativeViewContext) {
    field = ContentField("alice@example.com", text: principal, in: context)
    super.init(frame: .zero)
    identify("share-sheet")
    sheet.title("Share this session", in: context)
    field.field.describeContent("Add people")
    field.field.identify("share-add-principal")
    field.field.contentTypeForPrincipal()
    let entry = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    entry.append(field, share: 1)
    entry.append(grant)
    entry.append(add)
    let list = context.formSection("People", views: [people, entry])
    for section in [managed, access, mobile, list, error] as [NativeView] {
      sheet.fields.append(section)
    }
    addSubview(sheet)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  isolated deinit { copyTask?.cancel() }

  func show(_ input: ShareSheet, in context: NativeViewContext) {
    let state = input.state
    managed.isHidden = state.managedBy == nil
    managed.content = state.managedBy.map {
      ShareManagedNotice(
        automation: $0, open: input.actions.openManagingAutomation,
        close: input.done
      ).makeView(in: context)
    }
    access.content = sharing(input, in: context)
    mobile.isHidden = state.mobileLink == nil
    if let session = state.mobileLink {
      let section = ShareMobileSection(session: session, state: state, actions: input.actions)
      if let content = mobile.content {
        section.update(content, in: context)
      } else {
        mobile.content = section.makeView(in: context)
      }
    } else {
      mobile.content = nil
    }
    people.content = grants(input, in: context)
    if !state.roles.contains(role.value) { role.value = state.roles.first ?? .read }
    entry(input, in: context)
    error.isHidden = state.errorMessage == nil
    error.content = state.errorMessage.map { text in
      let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .start)
      let color = Theme.failure.resolve(in: context)
      row.append(contentIcon("exclamationmark.triangle.fill", color: color))
      row.append(reviewText(text, font: context.font(.body), color: color), share: 1)
      return context.formSection(views: [row])
    }
    sheet.actions.content = footer(input, in: context)
  }

  private func sharing(_ input: ShareSheet, in context: NativeViewContext) -> NativeView {
    let state = input.state
    let section = context.formSection()
    func detail(_ text: String) {
      section.append(contentLabel(text, font: context.font(.body), color: .secondaryText))
    }
    if state.isReadOnlySharing {
      detail("This server allows read-only sharing — invite others to view this session.")
      detail(
        "Please be careful when sharing. Read access will allow for reading of all session outputs."
      )
    } else {
      detail("Invite others to view or collaborate on this session.")
    }
    if let blocked = state.blockedReason {
      section.append(
        contentCaption(
          blocked, symbol: "exclamationmark.triangle", in: context,
          color: Theme.warning.resolve(in: context)
        ).named("share-blocked"))
    }
    var access = context
    access.isEnabled =
      context.isEnabled && input.actions.setGeneralAccess != nil
      && state.generalAccessOptions.count > 1
    section.append(
      access.formChoice(
        "General access",
        selection: NativeValue(
          get: { state.generalAccess }, set: { input.actions.setGeneralAccess?($0) }),
        options: state.generalAccessOptions.map { ($0, $0) }, identifier: "share-general-access"))
    if let set = input.actions.setWorkspaceFiles {
      let toggle = ContentToggle(
        "Workspace files",
        isOn: NativeValue(get: { state.workspaceFiles }, set: set),
        identifier: "share-workspace-files", in: context)
      section.append(
        NativeStack(
          spacing: Theme.Spacing.tiny,
          views: [
            toggle,
            context.formDetail("Let people with view access browse this session's files"),
          ]))
    }
    return section
  }

  private func grants(_ input: ShareSheet, in context: NativeViewContext) -> NativeView {
    if input.state.grants.isEmpty {
      return contentLabel("No grants yet.", font: context.font(.body), color: .secondaryText)
    }
    let list = NativeStack(spacing: Theme.Spacing.small)
    for person in input.state.grants {
      let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
      row.append(AuthorAvatar(name: person.principal).makeView(in: context))
      row.append(contentLabel(person.principal, font: context.font(.body)), share: 1)
      let id = "share-role-\(person.id)"
      if input.state.roles.count > 1 {
        let picker = roleMenu(person.role, roles: input.state.roles, in: context) { role in
          input.actions.setRole?(person, role)
        }
        picker.isEnabled = context.isEnabled && input.actions.setRole != nil
        row.append(picker.named(id))
      } else {
        row.append(
          contentLabel(person.role.title, font: context.font(.body), color: .secondaryText).named(
            id))
      }
      if let remove = input.actions.removeGrant {
        row.append(
          ContentAction(
            "Remove access", symbol: "xmark.circle", iconOnly: true,
            in: context
          ) { remove(person) }.named("share-remove-\(person.id)"))
      }
      list.append(row)
    }
    return list
  }

  private func roleMenu(
    _ current: ShareGrant.Role, roles: [ShareGrant.Role], in context: NativeViewContext,
    pick: @escaping @MainActor (ShareGrant.Role) -> Void
  ) -> ContentAction {
    let menu = contentMenu(
      current.title, symbol: "chevron.up.chevron.down", iconOnly: false,
      in: context
    ) {
      roles.map { value in
        .action(
          .init(title: value.title, symbol: current == value ? "checkmark" : nil) { pick(value) })
      }
    }
    menu.describeContent("Role, \(current.title)")
    return menu
  }

  private func entry(_ input: ShareSheet, in context: NativeViewContext) {
    let enabled =
      context.isEnabled && input.actions.addGrant != nil && input.state.blockedReason == nil
    field.setEditable(enabled)
    let submit: @MainActor () -> Void = { [principal, role] in
      let name = principal.value.trimmingCharacters(in: .whitespacesAndNewlines)
      guard enabled, !name.isEmpty else { return }
      input.actions.addGrant?(name, role.value)
      principal.value = ""
    }
    field.onSubmit = submit
    grant.content = ObservedContent { [weak self] in
      guard let self else { return nil }
      let role = self.role
      let menu = self.roleMenu(role.value, roles: input.state.roles, in: context) { value in
        role.value = value
      }
      menu.isEnabled = enabled
      return menu.named("share-add-role")
    }
    add.content = ObservedContent { [principal] in
      let button = ContentAction("Add", in: context, action: submit)
      button.isEnabled =
        enabled && !principal.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      return button.named("share-add")
    }
  }

  private func footer(_ input: ShareSheet, in context: NativeViewContext) -> NativeView {
    let row = InspectorFormSheet.strip()
    if let link = input.state.link {
      row.append(
        ObservedContent { [weak self] in
          guard let self else { return nil }
          let title = self.copied.value ? "Copied!" : "Copy link"
          return ContentAction(title, symbol: "link", in: context) { [weak self] in
            self?.copy(link, duration: input.copiedDuration)
          }.named("share-copy-link")
        })
      let share = ContentAction("Share…", symbol: "square.and.arrow.up", in: context) {}
      share.invoke = { [weak share] in
        guard let share else { return }
        #if os(macOS)
          NSSharingServicePicker(items: [link]).show(
            relativeTo: share.bounds, of: share, preferredEdge: .minY)
        #else
          share.presentFromFront(
            UIActivityViewController(activityItems: [link], applicationActivities: nil))
        #endif
      }
      row.append(share.named("share-link"))
    }
    row.appendSpace()
    row.append(
      InspectorFormSheet.action(
        "Done", id: "share-done", primary: true, in: context, perform: input.done))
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

#if os(macOS)
  extension NSTextField {
    fileprivate func contentTypeForPrincipal() { contentType = .emailAddress }
  }
#else
  extension UITextField {
    fileprivate func contentTypeForPrincipal() {
      textContentType = .emailAddress
      keyboardType = .emailAddress
      autocapitalizationType = .none
      autocorrectionType = .no
    }
  }
#endif
