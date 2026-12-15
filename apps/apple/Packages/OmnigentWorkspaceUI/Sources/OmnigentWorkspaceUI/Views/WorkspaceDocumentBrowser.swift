import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The browsing rail docks beside the document on wide screens and opens in a popover otherwise.
final class WorkspaceDocumentBrowser: WorkspaceSurface {
  private let filesDocked = StoredPreference("workspace.filesTreeDocked", default: true)
  private let changesDocked = StoredPreference("workspace.changedFilesDocked", default: true)
  private let page = WorkspacePage(frame: .zero)
  private let rail = WorkspacePage(frame: .zero)
  private let popover = WorkspacePopover()
  private let rule = WorkspaceRule()
  private let sidebar = WorkspaceButton(
    "Files tree", symbol: "sidebar.leading",
    id: "workspace.document.sidebar", iconOnly: true)
  private let back = WorkspaceButton(
    "Back", symbol: "chevron.backward",
    id: "workspace.document.back", iconOnly: true)
  private let forward = WorkspaceButton(
    "Forward", symbol: "chevron.forward",
    id: "workspace.document.forward", iconOnly: true)
  private let alternate = WorkspaceButton(
    "Show Changes", symbol: "plus.forwardslash.minus",
    id: "workspace.document.alternate", iconOnly: true)
  private var model: WorkspaceDocumentView?
  private var wide = false
  private var docked = false
  private var active = false
  private var prompting = false
  private var showsPopover = false
  private var showsDiff = false
  #if os(macOS)
    private let split = NSSplitView()
    private var railWidth: CGFloat = 240
  #else
    private let divider = WorkspaceRule()
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      split.isVertical = true
      split.dividerStyle = .thin
      split.delegate = self
      split.addArrangedSubview(page)
      addSubview(split)
    #else
      addSubview(page)
    #endif
    sidebar.invoke = { [weak self] in self?.toggleRail() }
    back.invoke = { [weak self] in self?.navigate(forward: false) }
    forward.invoke = { [weak self] in self?.navigate(forward: true) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(_ next: WorkspaceDocumentView) {
    let diff = next.showsDiff
    if showsDiff != diff || model?.model !== next.model || next.model.document == nil {
      popover.close()
    }
    model = next
    showsDiff = diff
    next.showDocument(in: page, context: context)
    updateToolbar(next)
    setDocked(wide && shouldDock && next.model.document != nil)
    if docked || showsPopover { showRail(next) }
    presentPendingQuestion()
  }

  override func attached(_ visible: Bool) {
    active = visible
    if visible { presentPendingQuestion() } else { popover.close() }
  }

  private var shouldDock: Bool { showsDiff ? changesDocked.value : filesDocked.value }

  private func navigate(forward: Bool) {
    guard let browser = model?.model else { return }
    Task { await browser.moveFileHistory(forward: forward) }
  }

  private func updateToolbar(_ next: WorkspaceDocumentView) {
    let browser = next.model
    let hasDocument = browser.document != nil
    display(rule, when: hasDocument)
    display(sidebar, when: hasDocument)
    display(back, when: hasDocument && !showsDiff)
    display(forward, when: hasDocument && !showsDiff)
    let destination = next.alternate
    display(alternate, when: destination != nil)
    guard hasDocument else { return }
    let label = showsDiff ? "Changed files" : "Files tree"
    sidebar.rename(label)
    sidebar.isEnabled = context.isEnabled
    let help = ((wide && shouldDock) || showsPopover ? "Hide " : "Show ") + label.lowercased()
    #if os(macOS)
      sidebar.toolTip = help
    #else
      sidebar.accessibilityHint = help
    #endif
    back.isEnabled = context.isEnabled && browser.currentFileVisits?.canGoBack == true
    forward.isEnabled = context.isEnabled && browser.currentFileVisits?.canGoForward == true
    alternate.isEnabled = context.isEnabled
    alternate.rename(showsDiff ? "View File" : "Show Changes")
    alternate.setSymbol(showsDiff ? "doc" : "plus.forwardslash.minus")
    alternate.invoke = {
      if let destination { Task { await browser.open(destination) } }
    }
  }

  private func toggleRail() {
    guard let next = model else { return }
    if wide {
      if showsDiff { changesDocked.value.toggle() } else { filesDocked.value.toggle() }
      refresh()
    } else if showsPopover {
      popover.close()
    } else {
      showRail(next)
      showsPopover = true
      updateToolbar(next)
      popover.present(rail, size: CGSize(width: 320, height: 400), from: sidebar) { [weak self] in
        self?.showsPopover = false
        self?.refresh()
      }
    }
  }

  private func showRail(_ next: WorkspaceDocumentView) {
    let browser = next.model
    let screen: any WorkspaceScreen
    if showsDiff {
      screen = ChangedFilesList(
        model: browser.changes, source: browser.source, actions: next.actions
      ) { [weak self] file in
        self?.popover.close()
        Task { await browser.open(.diff(path: file.path)) }
      }
    } else {
      screen = FileTreeView(
        model: browser.tree, source: browser.source, actions: next.actions
      ) { [weak self] entry in
        self?.popover.close()
        Task { await browser.chooseFile(entry.path) }
      }
    }
    rail.show(screen, context: context)
  }

  private func setDocked(_ visible: Bool) {
    guard visible != docked else { return }
    docked = visible
    #if os(macOS)
      if visible {
        split.insertArrangedSubview(rail, at: 0)
        split.setHoldingPriority(.defaultHigh, forSubviewAt: 0)
        split.setPosition(railWidth, ofDividerAt: 0)
      } else {
        railWidth = min(390, max(175, rail.frame.width))
        split.removeArrangedSubview(rail)
        rail.removeFromSuperview()
      }
    #else
      display(rail, when: visible)
      display(divider, when: visible)
    #endif
  }

  override func placeContents() {
    let hasDocument = model?.model.document != nil
    #if os(macOS)
      let edge: CGFloat = 26
    #else
      let edge: CGFloat = 40
    #endif
    let top = hasDocument ? edge + 11 : 0
    let width = bounds.width
    let height = max(0, bounds.height - top)
    if hasDocument {
      for (index, control) in [sidebar, back, forward].enumerated() {
        position(
          control, leading: 12 + CGFloat(index) * (edge + 6), top: 5, width: edge, height: edge)
      }
      position(alternate, leading: width - edge - 12, top: 5, width: edge, height: edge)
      rule.place(x: 0, y: top - 1, width: width, height: 1)
    }
    #if os(macOS)
      split.place(x: 0, y: top, width: width, height: height)
    #endif
    if wide != (width >= 720) {
      wide = width >= 720
      if wide { popover.close() }
      refresh()
    }
    #if os(iOS)
      let leading: CGFloat = docked ? 241 : 0
      if docked {
        position(rail, leading: 0, top: top, width: 240, height: height)
        position(divider, leading: 240, top: top, width: 1, height: height)
      }
      position(page, leading: leading, top: top, width: width - leading, height: height)
    #endif
  }

  private func presentPendingQuestion() {
    guard active, !prompting, let browser = model?.model else { return }
    let prompt: WorkspaceSavePrompt
    if let request = browser.closeRequest {
      prompt = WorkspaceSavePrompt(request, browser: browser)
    } else if let visit = browser.pendingFileVisit {
      prompt = WorkspaceSavePrompt(visit, browser: browser)
    } else {
      return
    }
    prompting = true
    let presented = askToSave(prompt.title, message: prompt.message) { [weak self] response in
      Task {
        await prompt.complete(response)
        self?.prompting = false
        self?.presentPendingQuestion()
      }
    }
    if !presented { prompting = false }
  }
}

#if os(macOS)
  extension WorkspaceDocumentBrowser: NSSplitViewDelegate {
    func splitView(
      _ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat,
      ofSubviewAt dividerIndex: Int
    ) -> CGFloat { 175 }

    func splitView(
      _ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat,
      ofSubviewAt dividerIndex: Int
    ) -> CGFloat { 390 }
  }
#endif

extension WorkspaceDocumentView {
  fileprivate var showsDiff: Bool {
    if case .diff = model.document { return true }
    return false
  }

  fileprivate var alternate: WorkspaceDocument? {
    if showsDiff {
      guard let diff = model.diff.value else { return nil }
      let path = model.changes.snapshot?.workingCopy == false ? model.document?.path : diff.newPath
      return path.map { .file(path: $0, line: nil) }
    }
    guard let path = model.document?.path, !path.hasPrefix("/"),
      SpreadsheetFormat.of(path: path) == nil
    else { return nil }
    return .diff(path: path)
  }
}
