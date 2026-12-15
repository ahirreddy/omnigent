public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Every file of a change set in one scroll, as a pull request's Files view shows it: a header
/// per file that collapses its diff, a menu that jumps to a file, and Collapse All. Views can sit
/// under lines and file headers (review conversations), and line numbers can choose lines.
public struct StackedDiffView: WorkspaceScreen {
  private let files: [FileDiff]
  private let annotations: StackedDiffAnnotations

  /// A stacked diff.
  /// - Parameters:
  ///   - files: The diffs, in patch order.
  ///   - annotations: What shows beside the lines.
  public init(files: [FileDiff], annotations: StackedDiffAnnotations = StackedDiffAnnotations()) {
    self.files = files
    self.annotations = annotations
  }

  /// Which of `anchors` go under which of the file's lines, counted across its hunks: each
  /// under the first line that carries it.
  static func placements(_ file: FileDiff, among anchors: Set<DiffLineAnchor>)
    -> [Int: [DiffLineAnchor]]
  {
    var placed: Set<DiffLineAnchor> = []
    var result: [Int: [DiffLineAnchor]] = [:]
    let lines = file.hunks.flatMap(\.lines)
    for (position, line) in lines.enumerated() {
      for anchor in DiffLineAnchor.all(line, path: file.path)
      where anchors.contains(anchor) && !placed.contains(anchor) {
        placed.insert(anchor)
        result[position, default: []].append(anchor)
      }
    }
    return result
  }

  /// Creates the native stacked diff viewer.
  public func makeView() -> NativeView {
    let pane = StackedViewer(frame: .zero)
    update(pane)
    return pane
  }

  /// Updates an existing stacked diff viewer in place.
  public func update(_ view: NativeView, context: NativeViewContext?) {
    guard let viewer = view as? StackedViewer else { return }
    viewer.bind(context) { [weak viewer] in viewer?.show(files, annotations: annotations) }
  }
}

private final class StackedViewer: WorkspaceSurface {
  private let jump = WorkspaceMenuButton()
  private let totals = PatchCounts()
  private let all = WorkspaceButton(
    "Collapse all files", symbol: "rectangle.compress.vertical", id: "workspace.diff.collapseAll",
    iconOnly: true)
  #if os(macOS)
    private let divider = NSBox()
  #else
    private let divider = UIView()
  #endif
  private var paths: [String] = []
  private var list: NativeView?
  private var collapsed: Set<String> = []
  private var scroll: StackedDiffScroll?
  private var allCollapsed: Bool { !paths.isEmpty && paths.allSatisfy(collapsed.contains) }

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      divider.boxType = .separator
    #else
      divider.backgroundColor = .separator
    #endif
    for child in [jump, totals, all, divider] as [NativeView] { addSubview(child) }
    all.invoke = { [weak self] in self?.toggleAll() }
    jump.commands = { [weak self] in
      self?.paths.map { path in
        WorkspaceCommand(title: path) { [weak self] in self?.go(to: path) }
      } ?? []
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(_ files: [FileDiff], annotations: StackedDiffAnnotations) {
    paths = files.map(\.path)
    collapsed.formIntersection(paths)
    jump.show(
      files.count == 1 ? "1 file" : "\(files.count) files", symbol: "doc.on.doc",
      help: "Jump to a file")
    totals.show(
      added: files.reduce(0) { $0 + $1.added }, removed: files.reduce(0) { $0 + $1.removed })
    all.rename(allCollapsed ? "Expand all files" : "Collapse all files")
    all.setSymbol(allCollapsed ? "rectangle.expand.vertical" : "rectangle.compress.vertical")
    var content = StackedDiffContent(files: files.map(StackedDiffFile.init(diff:)))
    content.annotations = annotations
    content.collapsed = collapsed
    content.scroll = scroll
    var actions = StackedDiffActions()
    actions.toggle = { [weak self] path in self?.toggle(path) }
    let screen = StackedDiffList(content: content, actions: actions)
    let view = list ?? screen.makeView()
    screen.update(view, context: context)
    display(view, when: true)
    list = view
  }

  private func toggleAll() {
    collapsed = allCollapsed ? [] : Set(paths)
    refresh()
  }

  private func toggle(_ path: String) {
    if !collapsed.insert(path).inserted { collapsed.remove(path) }
    refresh()
  }

  private func go(to path: String) {
    collapsed.remove(path)
    scroll = StackedDiffScroll(token: (scroll?.token ?? 0) + 1, target: .file(path))
    refresh()
  }

  override func placeContents() {
    let width = bounds.width
    #if os(macOS)
      let height: CGFloat = 34
    #else
      let height = max(44, jump.intrinsicContentSize.height + 6)
    #endif
    let button = min(width / 4, height)
    let span = min(width * 0.48, max(72, jump.intrinsicContentSize.width + 8))
    position(jump, leading: 12, top: 4, width: span, height: height - 8)
    position(totals, leading: 20 + span, top: 0, width: width - span - button - 32, height: height)
    position(all, leading: width - button - 10, top: 0, width: button, height: height)
    divider.place(x: 0, y: height, width: width, height: 1)
    list?.place(x: 0, y: height + 1, width: width, height: bounds.height - height - 1)
  }
}
