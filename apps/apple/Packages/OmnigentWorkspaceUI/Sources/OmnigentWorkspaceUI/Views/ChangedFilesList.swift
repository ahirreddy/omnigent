public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The session's changed files with their status and line counts. Selecting one opens its diff.
public struct ChangedFilesList: WorkspaceScreen {
  fileprivate let model: ChangesModel
  fileprivate let source: any WorkspaceDataSource
  fileprivate let actions: WorkspaceActions
  fileprivate let sandbox: WorkspaceListSandbox
  fileprivate let onOpen: (ChangedFile) -> Void

  /// A list.
  /// - Parameters:
  ///   - model: The changes state.
  ///   - source: Used for absolute paths.
  ///   - actions: Host hooks.
  ///   - sandbox: Whether the session sandbox can serve reads.
  ///   - onOpen: Opens a file's diff.
  public init(
    model: ChangesModel, source: any WorkspaceDataSource, actions: WorkspaceActions,
    sandbox: WorkspaceListSandbox = .available, onOpen: @escaping (ChangedFile) -> Void
  ) {
    self.model = model
    self.source = source
    self.actions = actions
    self.sandbox = sandbox
    self.onOpen = onOpen
  }

  /// Creates the native changed-files list.
  public func makeView() -> NativeView {
    let pane = ChangedFilesPane(frame: .zero)
    update(pane)
    return pane
  }

  /// Updates an existing changed-files list in place.
  public func update(_ view: NativeView, context: NativeViewContext?) {
    guard let pane = view as? ChangedFilesPane else { return }
    pane.bind(context) { [weak pane] in pane?.show(self) }
  }
}

private final class ChangedFilesPane: WorkspaceSurface {
  private let picker = WorkspaceComparisonPicker(frame: .zero)
  private let fallback = WorkspaceNotice(frame: .zero)
  private let status = WorkspaceStatus(frame: .zero)
  private let summary = ChangeSummary(frame: .zero)
  private let more = WorkspaceNotice(frame: .zero)
  private let load = WorkspaceListLoader()
  private var visible = false
  private var choosing = false
  private var hasFallback = false
  private var hasMore = false
  private weak var listed: ChangesModel?
  private var selection: String?
  #if os(macOS)
    private let table = MacChangedFilesTable.Coordinator()
    private let divider = NSBox()
    private let summaryDivider = NSBox()
  #else
    private let table = MobileChangedFilesController(style: .plain)
    private let divider = UIView()
    private let summaryDivider = UIView()
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      divider.boxType = .separator
      summaryDivider.boxType = .separator
    #else
      divider.backgroundColor = .separator
      summaryDivider.backgroundColor = .separator
    #endif
    identify("workspace.changes")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  override func attached(_ visible: Bool) {
    self.visible = visible
    if visible {
      refresh()
    } else {
      load.cancel()
      listed = nil
      #if os(iOS)
        detach(table)
      #endif
    }
  }

  func show(_ settings: ChangedFilesList) {
    let model = settings.model
    if visible {
      load.update(settings.sandbox, model: model) { resumed in
        if resumed || model.state.failure?.kind == .runnerOffline {
          await model.reload()
        } else if case .idle = model.state {
          await model.reload()
        }
      }
    }
    choosing = model.features.branchPoint || model.choice != .automatic
    display(picker, when: choosing)
    display(divider, when: choosing)
    if choosing { picker.show(model, context: context) }
    hasFallback = choosing && model.fallback != nil
    if let reason = model.fallback {
      fallback.show("Showing uncommitted changes. " + reason, symbol: "info.circle")
    }
    display(fallback, when: hasFallback)
    let state = model.state
    if settings.sandbox.showsHint(loaded: state.value != nil, failure: state.failure) {
      status.sandbox(settings.sandbox)
    } else {
      switch state {
      case .idle, .loading: status.loading("Loading changes")
      case .failed(let failure): status.failure(failure) { Task { await model.reload() } }
      case .loaded(let list):
        if !list.files.isEmpty || list.hasMore {
          show(list, settings: settings)
          return
        }
        status.show(
          "No Changes", symbol: "checkmark.circle",
          detail: "Files the agent creates, edits or deletes appear here.")
      }
    }
    listed = nil
    display(status, when: true)
    summary.removeFromSuperview()
    summaryDivider.removeFromSuperview()
    more.removeFromSuperview()
    #if os(macOS)
      table.scroll.removeFromSuperview()
    #else
      detach(table)
    #endif
  }

  private func show(_ list: ChangesList, settings: ChangedFilesList) {
    let model = settings.model
    let changed = listed === model && selection != model.selection
    listed = model
    selection = model.selection
    status.removeFromSuperview()
    display(summary, when: true)
    summary.show(list.totals, context: context)
    display(summaryDivider, when: true)
    hasMore = list.hasMore
    if list.hasMore {
      let note =
        model.snapshot == nil
        ? "The server listed the first \(list.files.count)."
        : "Some file names could not be displayed."
      more.show(note, symbol: "ellipsis")
    }
    display(more, when: list.hasMore)
    #if os(macOS)
      display(table.scroll, when: true)
      table.update(
        .init(
          files: list.files, selection: selection, select: { model.selection = $0 },
          source: settings.source, actions: settings.actions))
    #else
      if visible { attach(table) }
      table.update(
        .init(
          files: list.files, selection: selection, select: { model.selection = $0 },
          move: model.moveSelection(by:), source: settings.source, actions: settings.actions),
        minimumHeight: 44)
    #endif
    if visible, changed, let file = list.files.first(where: { $0.path == selection }) {
      settings.onOpen(file)
    }
  }

  override func placeContents() {
    let width = bounds.width
    var top: CGFloat = 0
    func place(_ child: NativeView, _ height: CGFloat) {
      child.place(x: 0, y: top, width: width, height: height)
      top += height
    }
    if choosing {
      place(picker, picker.height)
      if hasFallback { place(fallback, fallback.height(for: width)) }
      place(divider, 1)
    }
    if listed == nil {
      place(status, bounds.height - top)
      return
    }
    place(summary, summary.height(for: width))
    place(summaryDivider, 1)
    let foot: CGFloat = hasMore ? more.height(for: width) : 0
    let remaining = max(0, bounds.height - top - foot)
    #if os(macOS)
      place(table.scroll, remaining)
    #else
      place(table.view, remaining)
    #endif
    if hasMore { place(more, foot) }
  }
}
