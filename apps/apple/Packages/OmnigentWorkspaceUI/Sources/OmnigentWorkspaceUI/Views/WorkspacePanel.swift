public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The inspector panel: Files, Search and Changes tabs in a column narrow enough for an
/// inspector (about 280 to 360 points). Opening something sets the browser's document, which
/// `WorkspaceDocumentView` shows.
public struct WorkspacePanel: WorkspaceScreen {
  fileprivate let model: WorkspaceBrowserModel
  fileprivate let actions: WorkspaceActions

  /// A panel.
  /// - Parameters:
  ///   - model: The browser state.
  ///   - actions: Host hooks.
  public init(model: WorkspaceBrowserModel, actions: WorkspaceActions = .none) {
    self.model = model
    self.actions = actions
  }

  /// Creates the native panel.
  public func makeView() -> NativeView {
    let pane = WorkspacePanelPane(frame: .zero)
    update(pane)
    return pane
  }

  /// Updates an existing panel in place.
  public func update(_ view: NativeView, context: NativeViewContext?) {
    guard let pane = view as? WorkspacePanelPane else { return }
    pane.bind(context) { [weak pane] in pane?.show(self) }
  }
}

private final class WorkspacePanelPane: WorkspaceSurface {
  private let tabs = WorkspaceSegments(label: "Panel", id: "workspace.panel.tabs")
  private let page = WorkspacePage(frame: .zero)
  private let divider = WorkspaceRule()
  private var model: WorkspaceBrowserModel?

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(tabs)
    addSubview(divider)
    addSubview(page)
    tabs.choose = { [weak self] index in self?.choose(WorkspaceTab.allCases[index]) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  private func choose(_ tab: WorkspaceTab) {
    guard context.isEnabled else { return }
    model?.tab = tab
    refresh()
  }

  func show(_ next: WorkspacePanel) {
    let model = next.model
    self.model = model
    let cases = WorkspaceTab.allCases
    tabs.show(cases.map(\.title), selected: cases.firstIndex(of: model.tab) ?? 0)
    tabs.isEnabled = context.isEnabled
    #if os(macOS)
      for (index, tab) in cases.enumerated() {
        tabs.setImage(
          NSImage(systemSymbolName: tab.symbol, accessibilityDescription: nil),
          forSegment: index)
      }
    #endif
    let screen: any WorkspaceScreen
    switch model.tab {
    case .files:
      screen = FileTreeView(model: model.tree, source: model.source, actions: next.actions)
    case .search:
      screen = ContentSearchPanel(model: model.search, source: model.source, actions: next.actions)
      { match in
        Task { await model.open(.file(path: match.path, line: match.line)) }
      }
    case .changes:
      screen = ChangedFilesList(
        model: model.changes, source: model.source, actions: next.actions
      ) { file in
        Task { await model.open(.diff(path: file.path)) }
      }
    }
    page.show(screen, context: context)
  }

  override func placeContents() {
    let size = tabs.intrinsicContentSize
    let width = min(max(0, bounds.width - 16), size.width)
    tabs.place(x: floor((bounds.width - width) / 2), y: 8, width: width, height: size.height)
    let top = size.height + 16
    divider.place(x: 0, y: top, width: bounds.width, height: 1)
    page.place(x: 0, y: top + 1, width: bounds.width, height: bounds.height - top - 1)
  }

  #if os(macOS)
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      guard context.isEnabled, !isHiddenOrHasHiddenAncestor,
        let key = event.charactersIgnoringModifiers?.lowercased()
      else { return super.performKeyEquivalent(with: event) }
      let flags = event.modifierFlags.intersection([.control, .option, .command, .shift])
      if flags == [.command, .shift], key == "f" {
        choose(.search)
        return true
      }
      if flags == [.command, .option], let index = Int(key),
        WorkspaceTab.allCases.indices.contains(index - 1)
      {
        choose(WorkspaceTab.allCases[index - 1])
        return true
      }
      return super.performKeyEquivalent(with: event)
    }
  #else
    override var keyCommands: [UIKeyCommand] {
      guard context.isEnabled else { return [] }
      let search = UIKeyCommand(
        input: "f", modifierFlags: [.command, .shift],
        action: #selector(selectTab(_:)))
      search.discoverabilityTitle = "Search File Contents"
      return [search]
        + WorkspaceTab.allCases.enumerated().map { index, tab in
          let key = UIKeyCommand(
            input: String(index + 1), modifierFlags: [.command, .alternate],
            action: #selector(selectTab(_:)))
          key.discoverabilityTitle = tab.title
          return key
        }
    }

    @objc private func selectTab(_ command: UIKeyCommand) {
      if command.input == "f" {
        choose(.search)
      } else if let index = command.input.flatMap(Int.init),
        WorkspaceTab.allCases.indices.contains(index - 1)
      {
        choose(WorkspaceTab.allCases[index - 1])
      }
    }
  #endif
}
