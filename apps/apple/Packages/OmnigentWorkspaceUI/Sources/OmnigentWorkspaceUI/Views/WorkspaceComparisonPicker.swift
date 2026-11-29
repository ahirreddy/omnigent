import SwiftUI

/// Revision choices shared by the docked rail and its popover.
struct WorkspaceComparisonPicker: View {
  let model: ChangesModel
  @State private var showRevisions = false

  private var presets: [WorkspaceComparisonChoice] {
    model.features.branchPoint
      ? [.automatic, .workingCopy, .branchPoint] : [.automatic, .workingCopy]
  }

  var body: some View {
    HStack {
      Menu {
        ForEach(presets, id: \.self) { choice in
          Button(choice.title) { Task { await model.choose(choice) } }
        }
        if model.features.revisions {
          Button("Last Commit") {
            Task { await model.choose(.revisions(base: "HEAD~1", head: "HEAD")) }
          }
          Button("Custom Comparison…") { showRevisions = true }
        }
      } label: {
        Label(model.choice.title, systemImage: "arrow.triangle.branch")
          .lineLimit(1).truncationMode(.middle)
      }
      .help(model.snapshot?.title ?? "Choose a Git comparison")
      .accessibilityIdentifier("workspace.changes.comparison")
      Spacer(minLength: 0)
      Button("Refresh Changes", systemImage: "arrow.clockwise") { Task { await model.reload() } }
        .labelStyle(.iconOnly).buttonStyle(.borderless)
    }
    .font(.callout)
    .padding(.horizontal, 9).padding(.vertical, 5)
    .popover(isPresented: $showRevisions) {
      RevisionForm(model: model) { showRevisions = false }
    }
  }
}

private struct RevisionForm: View {
  let model: ChangesModel
  let close: () -> Void
  @State private var base = ""
  @State private var head = ""
  @State private var branches: [WorkspaceRevision] = []
  @State private var commits: [WorkspaceRevision] = []
  @State private var issue: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Compare Revisions").font(.headline)
      field("Base", placeholder: "Branch, tag or commit", text: $base)
      field("Head", placeholder: "Working Copy", text: $head)
      if let issue { Text(issue).font(.caption).foregroundStyle(.secondary) }
      HStack {
        Spacer()
        Button("Cancel", role: .cancel, action: close)
        Button("Compare") {
          let choice = WorkspaceComparisonChoice.revisions(
            base: base.trimmingCharacters(in: .whitespacesAndNewlines),
            head: head.trimmingCharacters(in: .whitespacesAndNewlines))
          close()
          Task { await model.choose(choice) }
        }
        .keyboardShortcut(.defaultAction)
        .disabled(base.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }
    .padding(14).frame(idealWidth: 350, maxWidth: 430)
    .onAppear {
      base = model.choice.base ?? ""
      head = model.choice.head
    }
    .task {
      do throws(WorkspaceFailure) {
        if model.features.refs { branches = try await model.suggestions(commits: false) }
        if model.features.commits { commits = try await model.suggestions(commits: true) }
      } catch { issue = error.message }
    }
  }

  private func field(_ name: String, placeholder: String, text: Binding<String>) -> some View {
    HStack {
      Text(name).frame(width: 36, alignment: .leading)
      TextField(placeholder, text: text).textFieldStyle(.roundedBorder)
      if !branches.isEmpty || !commits.isEmpty {
        Menu {
          if name == "Head" { Button("Working Copy") { text.wrappedValue = "" } }
          if !branches.isEmpty {
            Section("Branches and Tags") {
              ForEach(branches, id: \.revision) { ref in
                Button(ref.revision) { text.wrappedValue = ref.revision }
              }
            }
          }
          if !commits.isEmpty {
            Section("Commits") {
              ForEach(commits, id: \.revision) { commit in
                Button("\(commit.revision.prefix(8))  \(commit.subject)") {
                  text.wrappedValue = commit.revision
                }
              }
            }
          }
        } label: {
          Image(systemName: "list.bullet")
        }
        .accessibilityLabel("Choose \(name.lowercased()) revision")
      }
    }
  }
}
