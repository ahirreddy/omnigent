import Foundation
import OmnigentPlatform
import WebKit
import os

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The comments an HTML preview shows, and where it reports what the reader does with its text.
struct HTMLPreviewCommenting {
  /// The highlights.
  var marks: [HTMLCommentMark]
  /// The comment the panel shows, highlighted more strongly and scrolled to.
  var activeID: String?
  /// Told the reader's selections, clicks on highlights and zoom shortcuts.
  var received: (HTMLBridgeMessage) -> Void
}

/// HTML and SVG rendered by WebKit: stateless (a non-persistent store), the page's scripts off,
/// and links opening in the default browser rather than in the preview. With comments, the
/// app's comment script runs in its own content world.
struct HTMLPreview {
  let html: String
  /// The page zoom: 1 is 100%.
  var zoom = 1.0
  /// The latest find; a new id runs it.
  var find = HTMLFindRequest()
  /// Told whether the find matched.
  var found: (Bool) -> Void = { _ in }
  /// Comments on the page; `nil` leaves it without the comment script.
  var commenting: HTMLPreviewCommenting?

  @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
    private var loaded: String?
    private var lastFind = 0
    private var commenting: HTMLPreviewCommenting?
    /// The page's comment script is running and has the comments.
    private var bridgeReady = false
    private var pushed: (marks: [HTMLCommentMark], activeID: String?)?
    private weak var webView: WKWebView?

    /// Applies the zoom, runs a find not yet run and shows changed comments.
    func update(_ preview: HTMLPreview, in webView: WKWebView) {
      self.webView = webView
      commenting = preview.commenting
      load(preview.html, into: webView)
      if webView.pageZoom != preview.zoom { webView.pageZoom = preview.zoom }
      pushComments()
      guard preview.find.id != lastFind else { return }
      lastFind = preview.find.id
      let configuration = WKFindConfiguration()
      configuration.backwards = preview.find.backwards
      configuration.caseSensitive = false
      configuration.wraps = true
      let found = preview.found
      webView.find(preview.find.query, configuration: configuration) { result in
        found(result.matchFound)
      }
    }

    /// Loads `html` unless it is already showing.
    func load(_ html: String, into webView: WKWebView) {
      guard loaded != html else { return }
      loaded = html
      // The new page's script says when it is ready for the comments.
      bridgeReady = false
      pushed = nil
      webView.loadHTMLString(html, baseURL: nil)
    }

    /// Relays a message from the page's comment script.
    func received(_ message: HTMLBridgeMessage) {
      if message == .ready {
        bridgeReady = true
        pushed = nil
        pushComments()
      }
      commenting?.received(message)
    }

    private func pushComments() {
      guard bridgeReady, let commenting, let webView else { return }
      guard pushed?.marks != commenting.marks || pushed?.activeID != commenting.activeID else {
        return
      }
      pushed = (commenting.marks, commenting.activeID)
      let active = commenting.activeID.flatMap { id in commenting.marks.first { $0.id == id } }
      HTMLCommentBridge.push(commenting.marks, active: active, to: webView)
    }

    func webView(
      _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
      guard navigationAction.navigationType == .linkActivated,
        let url = navigationAction.request.url
      else { return .allow }
      #if os(macOS)
        NSWorkspace.shared.open(url)
      #else
        await UIApplication.shared.open(url)
      #endif
      return .cancel
    }
  }

  func makeView() -> Browser {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.defaultWebpagePreferences.allowsContentJavaScript = false
    let coordinator = Coordinator()
    if commenting != nil {
      let bridge = HTMLCommentBridge()
      bridge.received = { [weak coordinator] message in coordinator?.received(message) }
      bridge.install(in: configuration.userContentController)
    }
    let webView = Browser(
      configuration: configuration, coordinator: coordinator,
      commentsEnabled: commenting != nil)
    coordinator.update(self, in: webView)
    return webView
  }

  final class Browser: WKWebView {
    let coordinator: Coordinator
    let commentsEnabled: Bool

    init(configuration: WKWebViewConfiguration, coordinator: Coordinator, commentsEnabled: Bool) {
      self.coordinator = coordinator
      self.commentsEnabled = commentsEnabled
      super.init(frame: .zero, configuration: configuration)
      navigationDelegate = coordinator
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
  }
}

// MARK: - Preview Pane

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

// MARK: - Comment Bridge

/// Text selected in an HTML preview: what the reader sees, and which copy of it (0-based, in
/// document order) they picked.
nonisolated struct HTMLSelection: Hashable, Sendable {
  let text: String
  let occurrence: Int
}

/// A comment the HTML preview highlights: its anchor text and which copy of it it is on.
nonisolated struct HTMLCommentMark: Hashable, Sendable {
  let id: String
  let anchor: String
  let occurrence: Int?

  /// What the page script reads.
  var payload: [String: Any] {
    var payload: [String: Any] = ["id": id, "anchor_content": anchor]
    if let occurrence { payload["occ"] = occurrence }
    return payload
  }
}

/// A zoom shortcut pressed in the preview.
nonisolated enum HTMLZoomKey: String, Sendable {
  case zoomIn = "in"
  case zoomOut = "out"
  case reset
}

/// What the preview's comment script tells the app, as the web's bridge protocol.
nonisolated enum HTMLBridgeMessage: Equatable, Sendable {
  /// The script is in place and takes the comments.
  case ready
  /// The reader selected text.
  case selection(HTMLSelection)
  /// The reader clicked a comment's highlighted text.
  case commentClick(String)
  /// A click landed on no selection and no comment.
  case selectionCleared
  /// A zoom shortcut.
  case zoom(HTMLZoomKey)

  /// The message in a script message body; `nil` for a malformed one.
  static func parse(_ body: Any) -> Self? {
    guard let object = body as? [String: Any], let type = object["type"] as? String else {
      return nil
    }
    switch type {
    case "ready":
      return .ready
    case "selection":
      guard let text = object["text"] as? String,
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      else { return nil }
      let occurrence = object["occ"] as? Int ?? 0
      return .selection(HTMLSelection(text: text, occurrence: max(0, occurrence)))
    case "commentClick":
      guard let id = object["id"] as? String, !id.isEmpty else { return nil }
      return .commentClick(id)
    case "selectionCleared":
      return .selectionCleared
    case "zoom":
      return (object["action"] as? String).flatMap(HTMLZoomKey.init).map(Self.zoom)
    default:
      return nil
    }
  }
}

/// Runs the comment script in the preview and relays its messages. The script lives in its own
/// content world, so the page's scripts can't reach it; WebKit holds this handler strongly, so
/// it holds its receiver weakly.
final class HTMLCommentBridge: NSObject, WKScriptMessageHandler {
  static let world = WKContentWorld.world(name: "omnigent-html-comments")
  static let handlerName = "omniComments"
  private static let logger = Logger(
    subsystem: "com.omnigent.workspace", category: "HTMLCommentBridge")

  /// Told each message.
  var received: (HTMLBridgeMessage) -> Void = { _ in }

  /// Adds the script and this handler to `controller`.
  func install(in controller: WKUserContentController) {
    guard let source = Self.source else { return }
    controller.addUserScript(
      WKUserScript(
        source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: Self.world))
    controller.add(self, contentWorld: Self.world, name: Self.handlerName)
  }

  func userContentController(
    _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    guard let parsed = HTMLBridgeMessage.parse(message.body) else {
      Self.logger.error("Ignored a malformed HTML comment bridge message.")
      return
    }
    received(parsed)
  }

  /// Sends the comments and the selected one to the page script.
  static func push(_ marks: [HTMLCommentMark], active: HTMLCommentMark?, to webView: WKWebView) {
    let script = "omniComments.setComments(comments); omniComments.setActive(active);"
    let active: Any =
      active.map { mark -> [String: Any] in
        var payload = mark.payload
        payload["comment_id"] = mark.id
        return payload
      } ?? NSNull()
    webView.callAsyncJavaScript(
      script, arguments: ["comments": marks.map(\.payload), "active": active], in: nil,
      in: world
    ) { result in
      if case .failure(let error) = result {
        logger.error("Could not show the HTML comments: \(error.localizedDescription)")
      }
    }
  }

  /// The script, from the package's resources; `nil` (logged) when it is missing.
  private static let source: String? = {
    guard let url = Bundle.module.url(forResource: "HTMLCommentBridge", withExtension: "js") else {
      logger.fault("The HTML comment bridge script is missing from the bundle.")
      return nil
    }
    do {
      return try String(contentsOf: url, encoding: .utf8)
    } catch {
      logger.fault("Could not read the HTML comment bridge: \(error.localizedDescription)")
      return nil
    }
  }()
}
