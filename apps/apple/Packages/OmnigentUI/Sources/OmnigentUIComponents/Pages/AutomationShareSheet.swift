public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// "Share this automation" or "Share this workflow": the people and groups it is shared with,
/// at Read access only, as the web's dialog for an automation or a workflow.
nonisolated public struct AutomationShareState: Hashable, Sendable {
  /// What is shared.
  public enum Subject: Hashable, Sendable {
    /// An automation: each run's session goes to the people below.
    case automation
    /// A saved workflow: they may view, run and copy it.
    case workflow
  }

  /// One grantee.
  public struct Person: Hashable, Sendable, Identifiable {
    /// The id or email sent to the server.
    public var id: String
    /// Their name; the id follows when it differs.
    public var name: String

    /// Creates a person.
    public init(id: String, name: String) {
      self.id = id
      self.name = name
    }
  }

  /// Who it is shared with.
  public var people: [Person]
  /// The automation continues one session, whose shares the list replaces on each run.
  public var continuesSession: Bool
  /// The list is being read.
  public var isLoading: Bool
  /// A change is in flight.
  public var isSaving: Bool
  /// Why the list could not be read or the last change failed.
  public var errorMessage: String?
  /// What is shared.
  public var subject: Subject

  /// Creates the state.
  public init(
    people: [Person] = [], continuesSession: Bool = false, isLoading: Bool = false,
    isSaving: Bool = false, errorMessage: String? = nil, subject: Subject = .automation
  ) {
    self.subject = subject
    self.people = people
    self.continuesSession = continuesSession
    self.isLoading = isLoading
    self.isSaving = isSaving
    self.errorMessage = errorMessage
  }
}

/// The automation share sheet.
public struct AutomationShareSheet {
  fileprivate let state: AutomationShareState
  fileprivate let add: @MainActor (String) -> Void
  fileprivate let remove: @MainActor (String) -> Void
  fileprivate let done: @MainActor () -> Void

  /// Creates the sheet.
  /// - Parameters:
  ///   - state: The grants.
  ///   - add: Share with a person or group.
  ///   - remove: Stop sharing with one.
  ///   - done: Close.
  public init(
    state: AutomationShareState, add: @escaping @MainActor (String) -> Void,
    remove: @escaping @MainActor (String) -> Void, done: @escaping @MainActor () -> Void
  ) {
    self.state = state
    self.add = add
    self.remove = remove
    self.done = done
  }

  /// Creates the read-access controls for an automation or workflow.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let page = AutomationShareContent(frame: .zero)
    update(page, in: context)
    return page
  }

  /// Refreshes the list of recipients and available sharing actions.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? AutomationShareContent)?.show(self, in: context)
  }

  fileprivate var explanation: String {
    switch state.subject {
    case .automation: "Each run\u{2019}s session is shared with the people below, with Read access."
    case .workflow:
      "The people below can view this workflow, run it and make a copy. Their runs stay private."
    }
  }
}

private final class AutomationShareContent: NativeSlot {
  private let sheet = InspectorFormSheet(frame: .zero)
  private let person = NativeValue.local("")
  private var input: AutomationShareSheet?
  private var editor: ContentField?
  private var add: ContentAction?
  private let validation = NativeObservation()
  private let people = NativeSlot()
  private let error = NativeSlot()
  private let descriptionBox = NativeSlot()

  override init(frame: CGRect) {
    super.init(frame: frame)
    content = sheet
    identify("automation-share-sheet")
  }

  func show(_ model: AutomationShareSheet, in context: NativeViewContext) {
    input = model
    if editor == nil { prepare(in: context) }
    let state = model.state
    sheet.title(
      state.subject == .workflow ? "Share this workflow" : "Share this automation", in: context)
    let explanation = NativeStack(
      spacing: Theme.Spacing.small,
      views: [
        contentLabel(model.explanation, font: context.font(.body), color: .secondaryText)
      ])
    if state.continuesSession {
      explanation.append(
        context.formDetail(
          "Sharing it replaces the shares on the session it continues with this list, including people added there by hand, even at Edit or Manage. The owner and General access are kept."
        ))
    }
    descriptionBox.content = explanation
    people.content = list(model, in: context)
    error.content = state.errorMessage.map {
      reviewText($0, font: context.font(.body), color: .systemRed)
    }
    error.isHidden = state.errorMessage == nil
    let bar = InspectorFormSheet.strip()
    bar.appendSpace()
    bar.append(
      InspectorFormSheet.action(
        "Done", id: "automation-share-done", primary: true,
        in: context, perform: model.done))
    sheet.actions.content = bar
    editor?.setEditable(context.isEnabled && !state.isSaving)
    validation.bind { [person] in
      person.value.trimmingCharacters(in: .whitespacesAndNewlines)
    } update: { [weak self] text in
      self?.add?.isEnabled = context.isEnabled && !state.isSaving && !text.isEmpty
    }
    invalidateMeasurement()
  }

  private func prepare(in context: NativeViewContext) {
    let field = ContentField("alice@example.com", text: person, in: context)
    field.identifyEditor("automation-share-add-person")
    field.setVerbatim()
    field.field.describeContent("Add people")
    #if os(iOS)
      field.field.textContentType = .emailAddress
      field.field.keyboardType = .emailAddress
    #endif
    field.onSubmit = { [weak self] in self?.submit() }
    let button = ContentAction("Add", in: context) { [weak self] in self?.submit() }
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    row.append(field, share: 1)
    row.append(button.pageButton().named("automation-share-add"))
    sheet.fields.append(descriptionBox)
    sheet.fields.append(context.formSection("People", views: [people, row]))
    sheet.fields.append(error)
    editor = field
    add = button
  }

  private func list(_ model: AutomationShareSheet, in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(spacing: Theme.Spacing.small)
    if model.state.isLoading {
      stack.append(
        AutomationLoadingRow(title: "Loading…", verticalPadding: 0).makeView(in: context))
    } else if model.state.people.isEmpty {
      stack.append(context.formDetail("No grants yet."))
    }
    for person in model.state.people {
      let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
      row.append(AuthorAvatar(name: person.name).makeView(in: context))
      let identity = NativeStack(
        spacing: Theme.Spacing.tiny, views: [contentLabel(person.name, font: context.font(.body))])
      if person.name != person.id { identity.append(context.formDetail(person.id)) }
      row.append(identity, share: 1)
      row.append(context.formDetail("Read"))
      let remove = ContentAction(
        "Remove access", symbol: "xmark.circle", iconOnly: true, in: context
      ) {
        model.remove(person.id)
      }
      row.append(remove.named("automation-share-remove-\(person.id)"))
      stack.append(row)
    }
    return stack
  }

  private func submit() {
    guard let input, !input.state.isSaving,
      !person.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else {
      return
    }
    input.add(person.value)
    person.value = ""
  }
}
