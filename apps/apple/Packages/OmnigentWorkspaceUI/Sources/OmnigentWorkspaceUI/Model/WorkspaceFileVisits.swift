import Foundation

/// Navigation within a file tab, including the line it opened at.
struct WorkspaceFileVisits {
  var entries: [WorkspaceDocument]
  var index: Int
  var canGoBack: Bool { index > 0 }
  var canGoForward: Bool { index + 1 < entries.count }
}

struct WorkspaceFileVisit {
  let leaving: WorkspaceDocument
  let target: WorkspaceDocument
  let history: WorkspaceFileVisits
}

extension WorkspaceBrowserModel {
  var currentFileVisits: WorkspaceFileVisits? {
    guard let document else { return nil }
    return fileVisits[document.tabID] ?? WorkspaceFileVisits(entries: [document], index: 0)
  }

  /// Opens a sibling in the same tab. Explicit file links elsewhere still open their own tabs.
  func chooseFile(_ path: String) async {
    guard let document, path != document.path, var trail = currentFileVisits else { return }
    let target = WorkspaceDocument.file(path: path, line: nil)
    trail.entries[trail.index] = document
    trail.entries.removeSubrange((trail.index + 1)..<trail.entries.count)
    trail.entries.append(target)
    if trail.entries.count > 50 { trail.entries.removeFirst() }
    trail.index = trail.entries.count - 1
    await requestVisit(WorkspaceFileVisit(leaving: document, target: target, history: trail))
  }

  func moveFileHistory(forward: Bool) async {
    guard let document, var trail = currentFileVisits,
      forward ? trail.canGoForward : trail.canGoBack
    else { return }
    trail.entries[trail.index] = document
    trail.index += forward ? 1 : -1
    await requestVisit(
      WorkspaceFileVisit(leaving: document, target: trail.entries[trail.index], history: trail))
  }

  private func requestVisit(_ visit: WorkspaceFileVisit) async {
    if openDocuments.contains(where: { $0.tabID == visit.target.tabID }) {
      await open(visit.target)
    } else if editors[visit.leaving.path]?.isDirty == true {
      pendingFileVisit = visit
    } else {
      await applyVisit(visit)
    }
  }

  func finishVisit(_ visit: WorkspaceFileVisit, save: Bool) async {
    pendingFileVisit = nil
    guard document?.tabID == visit.leaving.tabID else { return }
    if let editor = editors[visit.leaving.path], editor.isDirty {
      if save {
        await editor.save()
        guard !editor.isDirty else { return }
      } else {
        editor.revert()
      }
    }
    await applyVisit(visit)
  }

  private func applyVisit(_ visit: WorkspaceFileVisit) async {
    guard document?.tabID == visit.leaving.tabID else { return }
    if !openDocuments.contains(where: { $0.tabID == visit.target.tabID }) {
      replaceTab(visit.leaving, with: visit.target)
      fileVisits[visit.leaving.tabID] = nil
      fileVisits[visit.target.tabID] = visit.history
    }
    await open(visit.target)
  }
}
