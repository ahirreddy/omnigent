import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Revision choices shared by the docked rail and its popover.
final class WorkspaceComparisonPicker: WorkspaceSurface {
  private let menuButton = WorkspaceMenuButton()
  private let reload = WorkspaceButton("Refresh Changes", symbol: "arrow.clockwise", iconOnly: true)
  private let popover = WorkspacePopover()
  private var model: ChangesModel?

  override init(frame: CGRect) {
    super.init(frame: frame)
    menuButton.identify("workspace.changes.comparison")
    menuButton.commands = { [weak self] in self?.commands() ?? [] }
    addSubview(menuButton)
    addSubview(reload)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(_ model: ChangesModel, context: NativeViewContext) {
    if self.model !== model { popover.close() }
    self.model = model
    use(context)
    menuButton.show(
      model.choice.title, symbol: "arrow.triangle.branch",
      help: model.snapshot?.title ?? "Choose a Git comparison")
    menuButton.isEnabled = context.isEnabled
    reload.isEnabled = context.isEnabled
    reload.invoke = { Task { await model.reload() } }
  }

  private func commands() -> [WorkspaceCommand] {
    guard let model else { return [] }
    let presets: [WorkspaceComparisonChoice] =
      model.features.branchPoint
      ? [.automatic, .workingCopy, .branchPoint] : [.automatic, .workingCopy]
    var commands = presets.map { choice in
      WorkspaceCommand(title: choice.title, selected: model.choice == choice) {
        Task { await model.choose(choice) }
      }
    }
    if model.features.revisions {
      commands.append(
        WorkspaceCommand(title: "Last Commit") {
          Task { await model.choose(.revisions(base: "HEAD~1", head: "HEAD")) }
        })
      commands.append(
        WorkspaceCommand(title: "Custom Comparison…") { [weak self] in self?.compare(model) })
    }
    return commands
  }

  private func compare(_ model: ChangesModel) {
    let form = RevisionForm(model: model) { [weak self] in self?.popover.close() }
    form.use(context)
    popover.present(form, size: form.preferredSize, from: menuButton)
  }

  override func attached(_ visible: Bool) {
    if !visible { popover.close() }
  }

  var height: CGFloat {
    #if os(macOS)
      max(32, menuButton.intrinsicContentSize.height + 10)
    #else
      max(44, menuButton.intrinsicContentSize.height + 10)
    #endif
  }

  override func placeContents() {
    let span = min(height, bounds.width / 3)
    let menu = max(0, min(menuButton.intrinsicContentSize.width + 12, bounds.width - span - 20))
    position(menuButton, leading: 9, top: 5, width: menu, height: height - 10)
    position(reload, leading: bounds.width - span - 4, top: 0, width: span, height: height)
  }
}

final class RevisionForm: WorkspaceSurface {
  private let model: ChangesModel
  private let close: () -> Void
  private let title = WorkspaceLabel("Compare Revisions", style: .heading)
  private let baseLabel = WorkspaceLabel("Base")
  private let headLabel = WorkspaceLabel("Head")
  private let base = WorkspaceInput(
    "Branch, tag or commit", id: "workspace.revision.base", label: "Base")
  private let head = WorkspaceInput("Working Copy", id: "workspace.revision.head", label: "Head")
  private let baseMenu = WorkspaceMenuButton()
  private let headMenu = WorkspaceMenuButton()
  private let issue = WorkspaceLabel(style: .caption, secondary: true)
  private let cancel = WorkspaceButton("Cancel")
  private let compare = WorkspaceButton("Compare", id: "workspace.revision.compare")
  private var branches: [WorkspaceRevision] = []
  private var commits: [WorkspaceRevision] = []
  private var fetch: Task<Void, Never>?

  init(model: ChangesModel, close: @escaping () -> Void) {
    self.model = model
    self.close = close
    super.init(frame: .zero)
    base.value = model.choice.base ?? ""
    head.value = model.choice.head
    base.changed = { [weak self] _ in self?.validate() }
    cancel.invoke = close
    compare.invoke = { [weak self] in self?.choose() }
    #if os(macOS)
      cancel.keyEquivalent = "\u{1b}"
      compare.keyEquivalent = "\r"
    #endif
    for field in [base, head] {
      field.escaped = close
      field.submitted = compare.invoke
    }
    baseMenu.show("Choose base revision", symbol: "list.bullet", iconOnly: true)
    headMenu.show("Choose head revision", symbol: "list.bullet", iconOnly: true)
    baseMenu.commands = { [weak self] in self?.commands(forHead: false) ?? [] }
    headMenu.commands = { [weak self] in self?.commands(forHead: true) ?? [] }
    for child in [title, baseLabel, base, headLabel, head, issue, cancel, compare] as [NativeView] {
      addSubview(child)
    }
    validate()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  private var trimmedBase: String { base.value.trimmingCharacters(in: .whitespacesAndNewlines) }

  private func validate() { compare.isEnabled = !trimmedBase.isEmpty }

  private func choose() {
    guard !trimmedBase.isEmpty else { return }
    let choice = WorkspaceComparisonChoice.revisions(
      base: trimmedBase, head: head.value.trimmingCharacters(in: .whitespacesAndNewlines))
    close()
    Task { [model] in await model.choose(choice) }
  }

  override func attached(_ visible: Bool) {
    fetch?.cancel()
    guard visible else { return }
    fetch = Task { [weak self, model] in
      do throws(WorkspaceFailure) {
        if model.features.refs {
          let refs = try await model.suggestions(commits: false)
          guard !Task.isCancelled else { return }
          self?.branches = refs
          self?.updateMenus()
        }
        if model.features.commits {
          let commits = try await model.suggestions(commits: true)
          guard !Task.isCancelled else { return }
          self?.commits = commits
          self?.updateMenus()
        }
      } catch {
        guard !Task.isCancelled else { return }
        self?.issue.value = error.message
        self?.requestLayout()
      }
    }
  }

  private func updateMenus() {
    let available = !branches.isEmpty || !commits.isEmpty
    display(baseMenu, when: available)
    display(headMenu, when: available)
    requestLayout()
  }

  private func commands(forHead: Bool) -> [WorkspaceCommand] {
    func pick(_ title: String, value: String, group: String? = nil) -> WorkspaceCommand {
      WorkspaceCommand(title: title, group: group) { [weak self] in
        if forHead { self?.head.value = value } else { self?.base.value = value }
        self?.validate()
      }
    }
    var items = forHead ? [pick("Working Copy", value: "")] : []
    items += branches.map { pick($0.revision, value: $0.revision, group: "Branches and Tags") }
    items += commits.map {
      pick("\($0.revision.prefix(8))  \($0.subject)", value: $0.revision, group: "Commits")
    }
    return items
  }

  private var rowHeight: CGFloat {
    #if os(macOS)
      max(26, base.intrinsicContentSize.height)
    #else
      max(44, base.intrinsicContentSize.height)
    #endif
  }

  var preferredSize: CGSize {
    CGSize(width: 390, height: 104 + title.intrinsicContentSize.height + 3 * rowHeight)
  }

  override func placeContents() {
    let width = max(0, bounds.width - 28)
    let row = rowHeight
    let heading = title.height(for: width)
    position(title, leading: 14, top: 14, width: width, height: heading)
    var top = 24 + heading
    let label = min(
      width / 3, max(baseLabel.intrinsicContentSize.width, headLabel.intrinsicContentSize.width))
    let option: CGFloat = branches.isEmpty && commits.isEmpty ? 0 : row
    for (name, field, menu) in [(baseLabel, base, baseMenu), (headLabel, head, headMenu)] {
      position(name, leading: 14, top: top, width: label, height: row)
      position(field, leading: 22 + label, top: top, width: width - label - option - 8, height: row)
      position(menu, leading: 14 + width - option, top: top, width: option, height: row)
      top += row + 10
    }
    let textHeight = min(issue.height(for: width), max(0, bounds.height - top - row - 22))
    position(issue, leading: 14, top: top, width: width, height: textHeight)
    top += textHeight + 8
    var edge = width + 14
    for button in [compare, cancel] {
      let span = min(width / 2 - 4, button.intrinsicContentSize.width + 10)
      edge -= span
      position(button, leading: edge, top: top, width: span, height: row)
      edge -= 8
    }
  }
}
