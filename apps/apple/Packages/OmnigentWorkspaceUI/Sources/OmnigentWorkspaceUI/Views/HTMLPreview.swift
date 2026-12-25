import CoreGraphics
import Foundation
import OmnigentPlatform
import WebKit
import os

struct HTMLPreview {
  let html: String
  var zoom = 1.0
  var find = HTMLFindRequest()
  var found: (Bool) -> Void = { _ in }
  var marks: [HTMLCommentMark]?
  var activeID: String?
  var received: ((HTMLBridgeMessage) -> Void)?

  @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
    private var loaded: String?
    private var lastFind = 0
    private var marks: [HTMLCommentMark]?
    private var activeID: String?
    private var receivedHandler: ((HTMLBridgeMessage) -> Void)?
    private var bridgeReady = false
    private var pushed: (marks: [HTMLCommentMark], activeID: String?)?
    private weak var webView: WKWebView?

    func update(_ preview: HTMLPreview, in webView: WKWebView) {
      (self.webView, marks, activeID, receivedHandler) = (
        webView, preview.marks, preview.activeID, preview.received
      )
      load(preview.html, into: webView)
      if webView.pageZoom != preview.zoom { webView.pageZoom = preview.zoom }
      pushComments()
      guard preview.find.id != lastFind else { return }
      lastFind = preview.find.id
      let configuration = WKFindConfiguration()
      (configuration.backwards, configuration.caseSensitive, configuration.wraps) = (
        preview.find.backwards, false, true
      )
      let found = preview.found
      webView.find(preview.find.query, configuration: configuration) { found($0.matchFound) }
    }

    func load(_ html: String, into webView: WKWebView) {
      guard loaded != html else { return }
      (loaded, bridgeReady, pushed) = (html, false, nil)
      webView.loadHTMLString(html, baseURL: nil)
    }

    func received(_ message: HTMLBridgeMessage) {
      if message == .ready {
        (bridgeReady, pushed) = (true, nil)
        pushComments()
      }
      receivedHandler?(message)
    }

    private func pushComments() {
      guard bridgeReady, let marks, let webView,
        pushed?.marks != marks || pushed?.activeID != activeID
      else { return }
      pushed = (marks, activeID)
      let active = activeID.flatMap { id in marks.first { $0.id == id } }
      HTMLCommentBridge.push(marks, active: active, to: webView)
    }

    func webView(
      _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
      guard navigationAction.navigationType == .linkActivated,
        let url = navigationAction.request.url
      else { return .allow }
      try? await ExternalURLOpener.open(url)
      return .cancel
    }
  }

  func makeView() -> Browser {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.defaultWebpagePreferences.allowsContentJavaScript = false
    let coordinator = Coordinator()
    if marks != nil {
      let bridge = HTMLCommentBridge()
      bridge.received = { [weak coordinator] in coordinator?.received($0) }
      bridge.install(in: configuration.userContentController)
    }
    let webView = Browser(
      configuration: configuration, coordinator: coordinator, commentsEnabled: marks != nil)
    coordinator.update(self, in: webView)
    return webView
  }

  final class Browser: WKWebView {
    let coordinator: Coordinator
    let commentsEnabled: Bool

    init(configuration: WKWebViewConfiguration, coordinator: Coordinator, commentsEnabled: Bool) {
      (self.coordinator, self.commentsEnabled) = (coordinator, commentsEnabled)
      super.init(frame: .zero, configuration: configuration)
      navigationDelegate = coordinator
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
  }
}

enum HTMLPreviewZoom {
  static let levels: [Double] = [
    0.25, 0.33, 0.5, 0.67, 0.75, 0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3, 4, 5,
  ]
  private static let epsilon = 0.001
  static func zoomedIn(_ current: Double) -> Double {
    levels.first { $0 > current + epsilon } ?? levels.last ?? current
  }
  static func zoomedOut(_ current: Double) -> Double {
    levels.last { $0 < current - epsilon } ?? levels.first ?? current
  }
  static func zoomed(_ current: Double, by key: HTMLZoomKey) -> Double {
    switch key {
    case .zoomIn: zoomedIn(current)
    case .zoomOut: zoomedOut(current)
    case .reset: 1
    }
  }
}

struct HTMLFindRequest: Equatable {
  var query = ""
  var backwards = false
  var id = 0
}

struct HTMLPreviewReview {
  let path: String
  let review: FileReviewContext
  let source: any WorkspaceDataSource
  let isDirty: Bool
  let selectedCommentID: NativeValue<String?>
  let comment: (FileTextSpan) -> Void
  let show: (String) -> Void

  var marks: [HTMLCommentMark] {
    let selected = selectedCommentID.value
    return review.comments.compactMap { comment in
      guard comment.isOpen || comment.id == selected, let anchor = comment.anchor else {
        return nil
      }
      return HTMLCommentMark(id: comment.id, anchor: anchor, occurrence: comment.htmlOccurrence)
    }
  }

  func existingComment(on selection: HTMLSelection) -> FileCommentLine? {
    let text = HTMLSelection.folded(selection.text)
    return review.openComments.first {
      $0.anchor.map(HTMLSelection.folded) == text
        && ($0.htmlOccurrence ?? 0) == selection.occurrence
    }
  }

  func span(_ selection: HTMLSelection, in html: String) -> FileTextSpan {
    let range = source.htmlSourceRange(
      of: selection.text, occurrence: selection.occurrence, in: html)
    return .html(selection.text, range: range, in: html, path: path)
  }
}

extension HTMLSelection {
  static func folded(_ text: String) -> String {
    text.unicodeScalars.split(whereSeparator: { $0.value <= 0x20 })
      .map { String(String.UnicodeScalarView($0)) }.joined(separator: " ")
  }
}

struct HTMLPreviewPane: SurfaceScreen {
  let html: String
  var comments: HTMLPreviewReview?
  func render(in surface: HTMLPreviewControls) { surface.show(html, comments: comments) }
}

final class HTMLPreviewControls: WorkspaceSurface {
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
  private var query: String { field.value.trimmingCharacters(in: .whitespacesAndNewlines) }

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubviews([field, toolbar])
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
      if let self, let selection, let comments {
        comments.comment(comments.span(selection, in: html))
      }
    }
  }

  func show(_ html: String, comments: HTMLPreviewReview?) {
    if !self.html.utf8.elementsEqual(html.utf8) { (zoom, missed, selection) = (1, false, nil) }
    (self.html, self.comments) = (html, comments)
    updatePage()
  }

  private func zoom(_ key: HTMLZoomKey) {
    zoom = HTMLPreviewZoom.zoomed(zoom, by: key)
    updatePage()
  }

  private func updatePage() {
    updateToolbar()
    let request = find
    let received: ((HTMLBridgeMessage) -> Void)?
    if comments != nil { received = { [weak self] in self?.received($0) } } else { received = nil }
    let preview = HTMLPreview(
      html: html, zoom: zoom, find: request,
      found: { [weak self] found in
        guard let self, find == request, query == request.query else { return }
        missed = !found
        updateToolbar()
      }, marks: comments?.marks, activeID: comments?.selectedCommentID.value, received: received)
    if let browser, browser.commentsEnabled == (comments != nil) {
      browser.coordinator.update(preview, in: browser)
    } else {
      installChild(&browser, preview.makeView())
    }
  }

  private func updateToolbar() {
    var controls: [NativeView] = [previous, nextMatch]
    field.isEnabled = context.isEnabled
    (previous.isEnabled, nextMatch.isEnabled) = (
      context.isEnabled && !query.isEmpty, context.isEnabled && !query.isEmpty
    )
    if missed { controls.append(missing) }
    if let comments, comments.review.canComment {
      controls.append(comment)
      comment.isEnabled = context.isEnabled && selection != nil && !comments.isDirty
      comment.setHelp(
        comments.isDirty
          ? "Save your changes to comment on a selection."
          : selection == nil ? "Select text to comment on it" : "Add a comment")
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

  private func received(_ message: HTMLBridgeMessage) {
    guard let comments else { return }
    defer { updateToolbar() }
    switch message {
    case .ready: break
    case .selection(let selected):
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
    case .zoom(let key): zoom(key)
    }
  }

  private func search(backwards: Bool) {
    let text = query
    guard !text.isEmpty else { return }
    find = HTMLFindRequest(query: text, backwards: backwards, id: find.id + 1)
    updatePage()
  }
}

nonisolated struct HTMLSelection: Hashable, Sendable {
  let text: String
  let occurrence: Int
}

nonisolated struct HTMLCommentMark: Hashable, Sendable {
  let id: String
  let anchor: String
  let occurrence: Int?
  var payload: [String: Any] {
    var payload: [String: Any] = ["id": id, "anchor_content": anchor]
    if let occurrence { payload["occ"] = occurrence }
    return payload
  }
}

nonisolated enum HTMLZoomKey: String, Sendable {
  case zoomIn = "in"
  case zoomOut = "out"
  case reset
}

nonisolated enum HTMLBridgeMessage: Equatable, Sendable {
  case ready
  case selection(HTMLSelection)
  case commentClick(String)
  case selectionCleared
  case zoom(HTMLZoomKey)

  static func parse(_ body: Any) -> Self? {
    guard let object = body as? [String: Any], let type = object["type"] as? String else {
      return nil
    }
    switch type {
    case "ready": return .ready
    case "selection":
      guard let text = object["text"] as? String,
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      else { return nil }
      return .selection(HTMLSelection(text: text, occurrence: max(0, object["occ"] as? Int ?? 0)))
    case "commentClick":
      guard let id = object["id"] as? String, !id.isEmpty else { return nil }
      return .commentClick(id)
    case "selectionCleared": return .selectionCleared
    case "zoom": return (object["action"] as? String).flatMap(HTMLZoomKey.init).map(Self.zoom)
    default: return nil
    }
  }
}

final class HTMLCommentBridge: NSObject, WKScriptMessageHandler {
  static let world = WKContentWorld.world(name: "omnigent-html-comments")
  static let handlerName = "omniComments"
  private static let logger = Logger(
    subsystem: "com.omnigent.workspace", category: "HTMLCommentBridge")
  var received: (HTMLBridgeMessage) -> Void = { _ in }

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

  static func push(_ marks: [HTMLCommentMark], active: HTMLCommentMark?, to webView: WKWebView) {
    let activePayload: Any =
      active.map { mark -> [String: Any] in
        var payload = mark.payload
        payload["comment_id"] = mark.id
        return payload
      } ?? NSNull()
    webView.callAsyncJavaScript(
      "omniComments.setComments(comments); omniComments.setActive(active);",
      arguments: ["comments": marks.map(\.payload), "active": activePayload], in: nil, in: world
    ) { result in
      if case .failure(let error) = result {
        logger.error("Could not show the HTML comments: \(error.localizedDescription)")
      }
    }
  }

  private static let source: String? = {
    guard let url = Bundle.module.url(forResource: "HTMLCommentBridge", withExtension: "js") else {
      logger.fault("The HTML comment bridge script is missing from the bundle.")
      return nil
    }
    do { return try String(contentsOf: url, encoding: .utf8) } catch {
      logger.fault("Could not read the HTML comment bridge: \(error.localizedDescription)")
      return nil
    }
  }()
}
