import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The HTML preview's zoom levels: Chrome's page-zoom presets, so it steps as the web's
/// preview and browser zoom do.
enum HTMLPreviewZoom {
  static let levels: [Double] = [
    0.25, 0.33, 0.5, 0.67, 0.75, 0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3, 4, 5,
  ]
  /// Tolerates float drift, so a level never steps to itself.
  private static let epsilon = 0.001

  /// The next level above `current`, or the largest.
  static func zoomedIn(_ current: Double) -> Double {
    levels.first { $0 > current + epsilon } ?? levels.last ?? current
  }

  /// The next level below `current`, or the smallest.
  static func zoomedOut(_ current: Double) -> Double {
    levels.last { $0 < current - epsilon } ?? levels.first ?? current
  }

  /// The level a zoom shortcut leads to.
  static func zoomed(_ current: Double, by key: HTMLZoomKey) -> Double {
    switch key {
    case .zoomIn: zoomedIn(current)
    case .zoomOut: zoomedOut(current)
    case .reset: 1
    }
  }
}

/// A find in the HTML preview; a new `id` runs it again (Return steps to the next match).
struct HTMLFindRequest: Equatable {
  var query = ""
  var backwards = false
  var id = 0
}

/// Comments on an HTML file's rendered page, as the web's `HtmlCommentViewer`: the file's
/// review, and the source the selected text is found in.
struct HTMLPreviewReview {
  let path: String
  let review: FileReviewContext
  let source: any WorkspaceDataSource
  /// Unsaved edits: comments wait until they are saved.
  let isDirty: Bool
  let selectedCommentID: NativeValue<String?>
  /// Opens the comment composer on a span.
  let comment: (FileTextSpan) -> Void
  /// Selects a comment and shows the panel.
  let show: (String) -> Void

  /// The comments the page highlights: the open ones, and a sent one the panel shows.
  var marks: [HTMLCommentMark] {
    let selected = selectedCommentID.value
    return review.comments.compactMap { comment in
      guard comment.isOpen || comment.id == selected, let anchor = comment.anchor else {
        return nil
      }
      return HTMLCommentMark(id: comment.id, anchor: anchor, occurrence: comment.htmlOccurrence)
    }
  }

  /// The open comment already on this copy of the selected text.
  func existingComment(on selection: HTMLSelection) -> FileCommentLine? {
    let text = HTMLSelection.folded(selection.text)
    return review.openComments.first { comment in
      comment.anchor.map(HTMLSelection.folded) == text
        && (comment.htmlOccurrence ?? 0) == selection.occurrence
    }
  }

  /// The span a comment on `selection` stores, offsets from the `html` source.
  func span(_ selection: HTMLSelection, in html: String) -> FileTextSpan {
    let range = source.htmlSourceRange(
      of: selection.text, occurrence: selection.occurrence, in: html)
    return .html(selection.text, range: range, in: html, path: path)
  }
}

extension HTMLSelection {
  /// `text` with whitespace runs folded to one space and trimmed, as the page compares it.
  static func folded(_ text: String) -> String {
    text.unicodeScalars
      .split(whereSeparator: { $0.value <= 0x20 })
      .map { String(String.UnicodeScalarView($0)) }
      .joined(separator: " ")
  }
}

/// The rendered HTML with the web preview's toolbar: find in the page, zoom that scales only
/// the document, as browser zoom does, and with a review, comments on the selected text.
struct HTMLPreviewPane: WorkspaceScreen {
  let html: String
  var comments: HTMLPreviewReview?

  func makeView() -> NativeView {
    let view = HTMLPreviewControls(frame: .zero)
    update(view)
    return view
  }

  func update(_ view: NativeView, context: NativeViewContext?) {
    guard let pane = view as? HTMLPreviewControls else { return }
    pane.bind(context) { [weak pane] in pane?.show(html, comments: comments) }
  }
}

private final class HTMLPreviewControls: WorkspaceSurface {
  private let field = WorkspaceInput("Find", id: "workspace.html.find")
  private let toolbar = WorkspaceControlRow(frame: .zero)
  private let previous = WorkspaceButton("Previous Match", symbol: "chevron.up", iconOnly: true)
  private let nextMatch = WorkspaceButton("Next Match", symbol: "chevron.down", iconOnly: true)
  private let missing = WorkspaceLabel("No matches", style: .caption, secondary: true, lines: 1)
  private let comment = WorkspaceButton(
    "Comment", symbol: "text.bubble", id: "workspace.html.comment", iconOnly: true)
  private let zoomButtons = PreviewZoomButtons()
  private var html = ""
  private var browser: HTMLPreview.Browser?
  private var comments: HTMLPreviewReview?
  private var zoom = 1.0
  private var find = HTMLFindRequest()
  private var missed = false
  private var selection: HTMLSelection?

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(field)
    addSubview(toolbar)
    toolbar.trailing = true
    field.changed = { [weak self] _ in
      self?.missed = false
      self?.updateToolbar()
    }
    field.submitted = { [weak self] in self?.search(backwards: false) }
    previous.invoke = { [weak self] in self?.search(backwards: true) }
    nextMatch.invoke = { [weak self] in self?.search(backwards: false) }
    zoomButtons.reset.invoke = { [weak self] in self?.zoom(.reset) }
    zoomButtons.increase.invoke = { [weak self] in self?.zoom(.zoomIn) }
    zoomButtons.decrease.invoke = { [weak self] in self?.zoom(.zoomOut) }
    comment.invoke = { [weak self] in
      guard let self, let selection, let comments else { return }
      comments.comment(comments.span(selection, in: html))
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(_ html: String, comments: HTMLPreviewReview?) {
    if !self.html.utf8.elementsEqual(html.utf8) {
      zoom = 1
      missed = false
      selection = nil
    }
    self.html = html
    self.comments = comments
    updatePage()
  }

  private func zoom(_ key: HTMLZoomKey) {
    zoom = HTMLPreviewZoom.zoomed(zoom, by: key)
    updatePage()
  }

  private func updatePage() {
    updateToolbar()
    let request = find
    let preview = HTMLPreview(
      html: html, zoom: zoom, find: request,
      found: { [weak self] found in
        guard let self, find == request, query == request.query else { return }
        missed = !found
        updateToolbar()
      },
      commenting: comments.map { review in
        HTMLPreviewCommenting(
          marks: review.marks, activeID: review.selectedCommentID.value,
          received: { [weak self] message in self?.received(message) })
      })
    if let browser, browser.commentsEnabled == (comments != nil) {
      browser.coordinator.update(preview, in: browser)
    } else {
      browser?.removeFromSuperview()
      let view = preview.makeView()
      browser = view
      addSubview(view)
    }
  }

  private var query: String { field.value.trimmingCharacters(in: .whitespacesAndNewlines) }

  private func updateToolbar() {
    var controls: [NativeView] = [previous, nextMatch]
    field.isEnabled = context.isEnabled
    previous.isEnabled = context.isEnabled && !query.isEmpty
    nextMatch.isEnabled = previous.isEnabled
    if missed { controls.append(missing) }
    if let comments, comments.review.canComment {
      controls.append(comment)
      comment.isEnabled = context.isEnabled && selection != nil && !comments.isDirty
      let help =
        comments.isDirty
        ? "Save your changes to comment on a selection."
        : selection == nil ? "Select text to comment on it" : "Add a comment"
      #if os(macOS)
        comment.toolTip = help
      #else
        comment.accessibilityHint = help
      #endif
    }
    controls.append(contentsOf: zoomButtons.buttons)
    zoomButtons.show(
      zoom, minimum: HTMLPreviewZoom.levels.first ?? zoom,
      maximum: HTMLPreviewZoom.levels.last ?? zoom, enabled: context.isEnabled)
    toolbar.use(context)
    toolbar.show(controls)
    requestLayout()
  }

  override func placeContents() {
    let inner = max(1, bounds.width - 24)
    let wraps = inner < toolbar.preferredWidth + 110
    let fieldWidth = wraps ? inner : min(220, inner - toolbar.preferredWidth - 6)
    let controlsWidth = wraps ? inner : inner - fieldWidth - 6
    let fieldHeight = max(22, field.intrinsicContentSize.height)
    let controlsHeight = toolbar.height(for: controlsWidth)
    let height = wraps ? fieldHeight + controlsHeight + 4 : max(fieldHeight, controlsHeight)
    position(
      field, leading: 12, top: wraps ? 6 : 6 + (height - fieldHeight) / 2,
      width: fieldWidth, height: fieldHeight)
    position(
      toolbar, leading: wraps ? 12 : fieldWidth + 18,
      top: wraps ? 10 + fieldHeight : 6 + (height - controlsHeight) / 2,
      width: controlsWidth, height: controlsHeight)
    browser?.place(x: 0, y: height + 12, width: bounds.width, height: bounds.height - height - 12)
  }

  /// What the reader did in the page, as the web's viewer handles its bridge.
  private func received(_ message: HTMLBridgeMessage) {
    guard let comments else { return }
    defer { updateToolbar() }
    switch message {
    case .ready:
      break
    case .selection(let selected):
      // Selecting text a comment is already on selects that comment instead.
      if let existing = comments.existingComment(on: selected) {
        selection = nil
        comments.show(existing.id)
      } else {
        selection = selected
      }
    case .commentClick(let id):
      selection = nil
      comments.show(id)
    case .selectionCleared:
      selection = nil
      comments.selectedCommentID.value = nil
    case .zoom(let key):
      zoom(key)
    }
  }

  private func search(backwards: Bool) {
    let text = query
    guard !text.isEmpty else { return }
    find = HTMLFindRequest(query: text, backwards: backwards, id: find.id + 1)
    updatePage()
  }
}
