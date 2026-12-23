import OmnigentPlatform

/// Folder actions, search filters and ordering for both file tree controllers.
struct FileTreeToolbar {
  let model: FileTreeModel
  let root: String
  let showsFilters: Bool
  let folderMenu: FileTreeFolderMenu
  let folderDraft: String?
  let isRefreshing: Bool
  let refresh: () -> Void
  let openFolder: (String) -> Void
  let cancelFolder: () -> Void
}

#if os(macOS)
  import AppKit

  final class MacFileTreeToolbar: WorkspaceSurface {
    private let controls = FileTreeControlRow()
    private let root = WorkspaceLabel(style: .caption, lines: 1)
    private let folder = WorkspaceInput("Folder path", id: "workspace.tree.folderPath")
    private let open = WorkspaceButton("Open", id: "workspace.tree.openFolder")
    private let cancel = WorkspaceButton("Cancel", id: "workspace.tree.cancelFolder")
    private let include = WorkspaceInput(
      "Files to include, e.g. src/**, *.ts", id: "workspace.tree.include")
    private let exclude = WorkspaceInput(
      "Files to exclude, e.g. **/test/**", id: "workspace.tree.exclude")
    private var content: FileTreeToolbar?
    private var reverse = false

    override init(frame: NSRect) {
      super.init(frame: frame)
      root.lineBreakMode = .byTruncatingHead
      root.identify("workspace.tree.root")
      folder.submitted = { [weak self] in self?.openPath() }
      folder.escaped = { [weak self] in self?.content?.cancelFolder() }
      open.invoke = folder.submitted
      cancel.invoke = folder.escaped
      include.changed = { [weak self] in self?.content?.model.include = $0 }
      exclude.changed = { [weak self] in self?.content?.model.exclude = $0 }
      addSubview(controls)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func openPath() { content?.openFolder(folder.value) }

    func show(_ next: FileTreeToolbar, direction: InterfaceDirection) {
      let focus = content?.folderDraft == nil && next.folderDraft != nil
      content = next
      reverse = direction == .rightToLeft
      root.align(reverse ? .right : .left)
      root.value = next.root
      display(root, when: !next.root.isEmpty)
      controls.show(
        next.model, isRefreshing: next.isRefreshing, refresh: next.refresh, rightToLeft: reverse,
        folder: next.folderMenu.isAvailable ? next.folderMenu : nil)
      for child in [folder, open, cancel] as [NSView] {
        display(child, when: next.folderDraft != nil)
      }
      if focus, let path = next.folderDraft {
        folder.value = path
        folder.focus()
      }
      display(include, when: next.showsFilters)
      display(exclude, when: next.showsFilters)
      include.value = next.model.include
      exclude.value = next.model.exclude
      needsLayout = true
    }

    func height(for width: CGFloat) -> CGFloat {
      guard let content else { return 0 }
      return controls.height(for: max(0, width - 16)) + 16
        + (content.root.isEmpty ? 0 : root.height(for: width - 16) + 4)
        + (content.showsFilters ? 52 : 0) + (content.folderDraft == nil ? 0 : 26)
    }

    override func placeContents() {
      guard let content else { return }
      let width = max(0, bounds.width - 16)
      var top: CGFloat = 8
      func place(_ view: NSView, _ left: CGFloat, _ span: CGFloat, height: CGFloat = 22) {
        view.place(
          x: 8 + (reverse ? width - left - span : left), y: top, width: span, height: height)
      }
      if !content.root.isEmpty {
        let height = root.height(for: width)
        place(root, 0, width, height: height)
        top += height + 4
      }
      let controlHeight = controls.height(for: width)
      place(controls, 0, width, height: controlHeight)
      top += controlHeight + 4
      if content.folderDraft != nil {
        let cancelWidth = min(cancel.intrinsicContentSize.width, width / 3)
        let openWidth = min(open.intrinsicContentSize.width, width / 3)
        let fieldWidth = max(0, width - cancelWidth - openWidth - 8)
        place(folder, 0, fieldWidth)
        place(open, fieldWidth + 4, openWidth)
        place(cancel, width - cancelWidth, cancelWidth)
        top += 26
      }
      if content.showsFilters {
        place(include, 0, width)
        top += 26
        place(exclude, 0, width)
      }
    }
  }
#else
  import UIKit

  extension MobileFileTreeControls {
    func height(for width: CGFloat) -> CGFloat {
      height(
        width: width, root: !rootLabel.isHidden, folder: !path.isHidden, filters: !include.isHidden,
        folderMenu: !folder.isHidden)
    }
  }
#endif
