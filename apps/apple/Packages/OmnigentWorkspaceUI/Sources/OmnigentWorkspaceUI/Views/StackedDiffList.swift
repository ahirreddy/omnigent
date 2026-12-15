public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Every file of a change set in one scroll, unified or side by side: a header per file that
/// collapses it, its hunks, unchanged context that expands ten lines at a time, views under
/// lines and headers, the active find match, and line numbers that choose lines for a review.
public struct StackedDiffList: WorkspaceScreen {
  private let content: StackedDiffContent
  private let actions: StackedDiffActions

  /// A stacked diff.
  /// - Parameters:
  ///   - content: What it shows.
  ///   - actions: What its controls do.
  public init(content: StackedDiffContent, actions: StackedDiffActions = StackedDiffActions()) {
    self.content = content
    self.actions = actions
  }

  /// Creates the native stacked diff list.
  public func makeView() -> NativeView {
    let view = StackedDiffPane(frame: .zero)
    update(view)
    return view
  }

  /// Updates an existing stacked diff list in place.
  public func update(_ view: NativeView, context: NativeViewContext?) {
    guard let pane = view as? StackedDiffPane else { return }
    pane.bind(context) { [weak pane] in pane?.show(content, actions: actions) }
  }
}

struct StackedDiffPage {
  let layout: StackedDiffLayout
  let content: StackedDiffContent
  let actions: StackedDiffActions
  let split: Bool
  let width: CGFloat
  let height: CGFloat

  func review(line: DiffLine, path: String, hunk: Int?) -> PatchLineReview? {
    let gutter = (DiffGutter.isCompact(width) ? DiffGutter.compactWidth : DiffGutter.width * 2) + 8
    return PatchLineReview(
      anchor: DiffLineAnchor.of(line, path: path), hunk: hunk, gutter: gutter,
      annotations: content.annotations)
  }

  func review(
    _ cell: SplitCell?, side: DiffLineAnchor.Side, path: String, hunk: Int?
  ) -> PatchLineReview? {
    PatchLineReview(
      anchor: cell.map { DiffLineAnchor(path: path, side: side, line: $0.number) },
      hunk: hunk, gutter: 52, annotations: content.annotations)
  }
}

/// Only changes to the projected rows invalidate the document's geometry.
private final class StackedDiffPane: WorkspaceSurface {
  private let projection = StackedDiffProjection()
  #if os(macOS)
    private let scroll = MacStackedDiffScroll()
  #else
    private let scroll = MobileStackedDiffCollection()
  #endif
  private var content: StackedDiffContent?
  private var actions = StackedDiffActions()
  private var renderedSize: CGSize?

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(scroll)
    identify("workspace.stacked-diff")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(_ content: StackedDiffContent, actions: StackedDiffActions) {
    self.content = content
    self.actions = actions
    _ = CodeTypography.shared.nativeFont(size: 12)
    renderedSize = nil
  }

  override func placeContents() {
    guard let content, bounds.width > 0, renderedSize != bounds.size else { return }
    renderedSize = bounds.size
    scroll.place(in: bounds)
    let split = content.layout.resolved(width: bounds.width) == .split
    let layout = projection.layout(content, split: split, expands: actions.expand != nil)
    let page = StackedDiffPage(
      layout: layout, content: content, actions: actions, split: split,
      width: bounds.width, height: bounds.height)
    scroll.show(page, environment: context)
  }
}

/// A line whose number chooses it for a review: a click takes the line, and on the Mac
/// Shift-click extends the choice within its side and hunk.
struct PatchLineReview {
  let anchor: DiffLineAnchor
  let hunk: Int
  let gutter: CGFloat
  private let annotations: StackedDiffAnnotations
  private let select: @MainActor (DiffLineSelection) -> Void

  init?(anchor: DiffLineAnchor?, hunk: Int?, gutter: CGFloat, annotations: StackedDiffAnnotations) {
    guard let anchor, let hunk, let select = annotations.select else { return nil }
    self.anchor = anchor
    self.hunk = hunk
    self.gutter = gutter
    self.annotations = annotations
    self.select = select
  }

  var label: String { "Comment on line \(anchor.line)" }
  var selected: Bool { annotations.selection?.contains(anchor) == true }

  func choose(extend: Bool = false) {
    if extend, let current = annotations.selection {
      select(current.extended(to: anchor, hunk: hunk))
    } else {
      select(
        DiffLineSelection(
          path: anchor.path, side: anchor.side, start: anchor.line, end: anchor.line, hunk: hunk))
    }
  }
}
