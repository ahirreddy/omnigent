import OmnigentPlatform
public import SwiftUI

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
public struct AutomationShareSheet: View {
  private let state: AutomationShareState
  private let add: @MainActor (String) -> Void
  private let remove: @MainActor (String) -> Void
  private let done: @MainActor () -> Void
  @State private var newPerson = ""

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

  /// The sheet.
  public var body: some View {
    NavigationStack {
      Form {
        Section {
          Text(explanation).foregroundStyle(.secondary)
          if state.continuesSession {
            Text(
              "Sharing it replaces the shares on the session it continues with this list, including people added there by hand, even at Edit or Manage. The owner and General access are kept."
            )
            .font(.callout).foregroundStyle(.secondary)
          }
        }
        Section("People") {
          if state.isLoading {
            LoadingCaption(title: "Loading\u{2026}")
          } else if state.people.isEmpty {
            Text("No grants yet.").foregroundStyle(.secondary)
          }
          ForEach(state.people) { person in
            HStack {
              AuthorAvatar(name: person.name)
              VStack(alignment: .leading) {
                Text(person.name)
                if person.name != person.id {
                  Text(person.id).font(.caption).foregroundStyle(.secondary)
                }
              }
              Spacer()
              Text("Read").foregroundStyle(.secondary)
              Button("Remove", systemImage: "xmark.circle") { remove(person.id) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Remove access")
                .accessibilityLabel("Remove access")
                .accessibilityIdentifier("automation-share-remove-\(person.id)")
            }
          }
          HStack {
            TextField("Add people", text: $newPerson, prompt: Text("alice@example.com"))
              .textContentType(.emailAddress)
              .onSubmit(submit)
              .accessibilityIdentifier("automation-share-add-person")
            Button("Add", action: submit)
              .disabled(newPerson.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
              .accessibilityIdentifier("automation-share-add")
          }
          .disabled(state.isSaving)
        }
        if let error = state.errorMessage {
          Section {
            Label(error, systemImage: "exclamationmark.triangle.fill")
              .foregroundStyle(Theme.failure)
              .textSelection(.enabled)
          }
        }
      }
      .formStyle(.grouped)
      .navigationTitle(
        state.subject == .workflow ? "Share this workflow" : "Share this automation"
      )
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done", action: done).accessibilityIdentifier("automation-share-done")
        }
      }
    }
    #if os(macOS)
      .frame(width: 480, height: 460)
    #endif
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("automation-share-sheet")
  }

  private var explanation: String {
    switch state.subject {
    case .automation: "Each run\u{2019}s session is shared with the people below, with Read access."
    case .workflow:
      "The people below can view this workflow, run it and make a copy. Their runs stay private."
    }
  }

  private func submit() {
    guard !newPerson.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
    add(newPerson)
    newPerson = ""
  }
}
