import SwiftUI

/// The document and its browsable Files or Changes list, docked in a wide inspector.
struct WorkspaceDocumentBrowser<Content: View>: View {
  let model: WorkspaceBrowserModel
  let actions: WorkspaceActions
  @ViewBuilder let content: Content
  @AppStorage("workspace.filesTreeDocked") private var filesDocked = true
  @AppStorage("workspace.changedFilesDocked") private var changesDocked = true
  @State private var popover = false

  private var showsDiff: Bool {
    if case .diff = model.document { return true }
    return false
  }

  var body: some View {
    GeometryReader { geometry in
      let wide = geometry.size.width >= 720
      let docked = showsDiff ? changesDocked : filesDocked
      if model.document != nil {
        VStack(spacing: 0) {
          toolbar(wide: wide, docked: docked)
          Divider()
          #if os(macOS)
            HSplitView {
              if wide && docked { rail.frame(minWidth: 175, idealWidth: 240, maxWidth: 390) }
              documentContent.frame(maxWidth: .infinity)
            }
          #else
            HStack(spacing: 0) {
              if wide && docked {
                rail.frame(width: 240)
                Divider()
              }
              documentContent
            }
          #endif
        }
      } else {
        content
      }
    }
    .environment(model)
    .confirmationDialog(
      "Save changes before leaving this file?",
      isPresented: Binding(
        get: { model.pendingFileVisit != nil }, set: { if !$0 { model.pendingFileVisit = nil } }),
      titleVisibility: .visible, presenting: model.pendingFileVisit
    ) { visit in
      Button("Save") { Task { await model.finishVisit(visit, save: true) } }
      Button("Don't Save", role: .destructive) {
        Task { await model.finishVisit(visit, save: false) }
      }
      Button("Cancel", role: .cancel) { model.pendingFileVisit = nil }
    }
  }

  private func toolbar(wide: Bool, docked: Bool) -> some View {
    HStack(spacing: 10) {
      let label = showsDiff ? "Changed files" : "Files tree"
      Button {
        if !wide {
          popover.toggle()
        } else if showsDiff {
          changesDocked.toggle()
        } else {
          filesDocked.toggle()
        }
      } label: {
        Image(systemName: "sidebar.leading")
      }
      .accessibilityLabel(label)
      .help((wide && docked || !wide && popover ? "Hide " : "Show ") + label.lowercased())
      .popover(isPresented: $popover) {
        rail.frame(minWidth: 275, idealWidth: 320, minHeight: 240, idealHeight: 400)
      }
      if !showsDiff {
        Button("Back", systemImage: "chevron.left") {
          Task { await model.moveFileHistory(forward: false) }
        }
        .disabled(model.currentFileVisits?.canGoBack != true)
        Button("Forward", systemImage: "chevron.right") {
          Task { await model.moveFileHistory(forward: true) }
        }
        .disabled(model.currentFileVisits?.canGoForward != true)
      }
      Spacer()
      if showsDiff {
        if let path = workingFile {
          Button("View File", systemImage: "doc") {
            Task { await model.open(.file(path: path, line: nil)) }
          }
        }
      } else if let path = model.document?.path, !path.hasPrefix("/"),
        SpreadsheetFormat.of(path: path) == nil
      {
        Button("Show Changes", systemImage: "plus.forwardslash.minus") {
          Task { await model.open(.diff(path: path)) }
        }
      }
    }
    .labelStyle(.iconOnly)
    .buttonStyle(.borderless)
    .padding(.horizontal, 12)
    .padding(.vertical, 5)
  }

  @ViewBuilder private var documentContent: some View {
    if model.document?.path.hasPrefix("/") == true && !model.source.canBrowseHost {
      ContentUnavailableView(
        "Owner access required", systemImage: "lock",
        description: Text("Only the session owner can view files outside the working folder."))
    } else {
      content
    }
  }

  private var workingFile: String? {
    guard let diff = model.diff.value else { return nil }
    if model.changes.snapshot?.workingCopy == false { return model.document?.path }
    return diff.newPath
  }

  @ViewBuilder private var rail: some View {
    if showsDiff {
      ChangedFilesList(model: model.changes, source: model.source, actions: actions) { file in
        popover = false
        Task { await model.open(.diff(path: file.path)) }
      }
    } else {
      FileTreeView(model: model.tree, source: model.source, actions: actions) { entry in
        popover = false
        Task { await model.chooseFile(entry.path) }
      }
    }
  }
}
