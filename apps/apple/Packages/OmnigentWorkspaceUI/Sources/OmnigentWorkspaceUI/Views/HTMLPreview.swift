import CoreGraphics
import Foundation
import OmnigentPlatform
import WebKit
import os

struct HTMLPreviewReview {
  let path: String, review: FileReviewContext, source: any WorkspaceDataSource, isDirty: Bool
  let selectedCommentID: NativeValue<String?>, comment: (FileTextSpan) -> Void, show: (String) -> Void
  var marks: [HTMLCommentMark] {
    let selected = selectedCommentID.value
    return review.comments.compactMap { comment in
      guard comment.isOpen || comment.id == selected, let anchor = comment.anchor else { return nil }
      return HTMLCommentMark(id: comment.id, anchor: anchor, occurrence: comment.htmlOccurrence)
    }
  }
  func existingComment(on selection: HTMLSelection) -> FileCommentLine? {
    let text = HTMLSelection.folded(selection.text)
    return review.openComments.first { $0.anchor.map(HTMLSelection.folded) == text && ($0.htmlOccurrence ?? 0) == selection.occurrence }
  }
  func span(_ selection: HTMLSelection, in html: String) -> FileTextSpan {
    .html(selection.text, range: source.htmlSourceRange(of: selection.text, occurrence: selection.occurrence, in: html), in: html, path: path)
  }
}
extension HTMLSelection {
  static func folded(_ text: String) -> String {
    text.unicodeScalars.split(whereSeparator: { $0.value <= 0x20 }).map { String(String.UnicodeScalarView($0)) }.joined(separator: " ")
  }
}
struct HTMLPreviewPane: SurfaceScreen {
  let html: String
  var comments: HTMLPreviewReview?
  func render(in surface: HTMLPreviewControls) { surface.show(html, comments: comments) }
}
final class HTMLPreviewControls: WorkspaceSurface {
  private static let zoomLevels: [Double] = [0.25, 0.33, 0.5, 0.67, 0.75, 0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3, 4, 5]
  private let field = WorkspaceInput("Find", id: "workspace.html.find"), toolbar = WorkspaceControlRow(frame: .zero)
  private let previous = WorkspaceButton("Previous Match", symbol: "chevron.up", iconOnly: true)
  private let nextMatch = WorkspaceButton("Next Match", symbol: "chevron.down", iconOnly: true)
  private let missing = WorkspaceLabel("No matches", style: .caption, secondary: true, lines: 1), zoomButtons = PreviewZoomButtons()
  private let comment = WorkspaceButton("Comment", symbol: "text.bubble", id: "workspace.html.comment", iconOnly: true)
  private var html = "", loadedHTML: String?, webView: WKWebView?, bridge: HTMLWebDelegate?
  private var pushed: (marks: [HTMLCommentMark], activeID: String?)?, comments: HTMLPreviewReview?, selection: HTMLSelection?
  private var commentsEnabled = false, bridgeReady = false, zoom = 1.0, findID = 0, missed = false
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
    comment.invoke = { [weak self] in if let self, let selection, let comments { comments.comment(comments.span(selection, in: html)) } }
  }
  func show(_ html: String, comments: HTMLPreviewReview?) {
    if !self.html.utf8.elementsEqual(html.utf8) { (zoom, missed, selection) = (1, false, nil) }
    (self.html, self.comments) = (html, comments)
    updatePage()
  }
  private func zoom(_ key: HTMLZoomKey) {
    zoom = switch key {
      case .zoomIn: Self.zoomLevels.first { $0 > zoom + 0.001 } ?? Self.zoomLevels.last ?? zoom
      case .zoomOut: Self.zoomLevels.last { $0 < zoom - 0.001 } ?? Self.zoomLevels.first ?? zoom
      case .reset: 1
      }
    updatePage()
  }
  private func ensureWebView() -> WKWebView {
    let wantsComments = comments != nil
    if let webView, commentsEnabled == wantsComments { return webView }
    let config = WKWebViewConfiguration(), delegate = HTMLWebDelegate()
    (config.websiteDataStore, config.defaultWebpagePreferences.allowsContentJavaScript, delegate.owner) = (.nonPersistent(), false, self)
    if wantsComments { delegate.install(in: config.userContentController) }
    let created = WKWebView(frame: .zero, configuration: config)
    created.navigationDelegate = delegate
    (bridge, commentsEnabled, loadedHTML, bridgeReady, pushed) = (delegate, wantsComments, nil, false, nil)
    installChild(\.webView, created)
    return created
  }
  private func updatePage() {
    updateToolbar()
    let view = ensureWebView()
    if loadedHTML != html {
      (loadedHTML, bridgeReady, pushed) = (html, false, nil)
      view.loadHTMLString(html, baseURL: nil)
    }
    if view.pageZoom != zoom { view.pageZoom = zoom }
    pushComments()
  }
  private func pushComments() {
    guard bridgeReady, let comments, let webView else { return }
    let (marks, activeID) = (comments.marks, comments.selectedCommentID.value)
    guard pushed?.marks != marks || pushed?.activeID != activeID else { return }
    pushed = (marks, activeID)
    HTMLWebDelegate.push(marks, active: activeID.flatMap { id in marks.first { $0.id == id } }, to: webView)
  }
  private func updateToolbar() {
    field.isEnabled = context.isEnabled
    setEnabled([previous, nextMatch], context.isEnabled && !field.value.trimmed.isEmpty)
    var controls: [NativeView] = [previous, nextMatch] + (missed ? [missing] : [])
    if let comments, comments.review.canComment {
      controls.append(comment)
      comment.isEnabled = context.isEnabled && selection != nil && !comments.isDirty
      comment.setHelp(comments.isDirty ? "Save your changes to comment on a selection." : selection == nil ? "Select text to comment on it" : "Add a comment")
    }
    zoomButtons.show(zoom, minimum: Self.zoomLevels.first ?? zoom, maximum: Self.zoomLevels.last ?? zoom, enabled: context.isEnabled)
    toolbar.use(context)
    toolbar.show(controls + zoomButtons.buttons)
    requestLayout()
  }
  override func placeContents() {
    let inner = max(1, bounds.width - 24), wraps = inner < toolbar.preferredWidth + 110
    let fieldWidth = wraps ? inner : min(220, inner - toolbar.preferredWidth - 6), controlsWidth = wraps ? inner : inner - fieldWidth - 6
    let (fieldHeight, controlsHeight) = (max(22, field.intrinsicContentSize.height), toolbar.height(for: controlsWidth))
    let height = wraps ? fieldHeight + controlsHeight + 4 : max(fieldHeight, controlsHeight)
    position(field, leading: 12, top: wraps ? 6 : 6 + (height - fieldHeight) / 2, width: fieldWidth, height: fieldHeight)
    position(toolbar, leading: wraps ? 12 : fieldWidth + 18, top: wraps ? 10 + fieldHeight : 6 + (height - controlsHeight) / 2, width: controlsWidth, height: controlsHeight)
    webView?.place(x: 0, y: height + 12, width: bounds.width, height: bounds.height - height - 12)
  }
  fileprivate func received(_ message: HTMLBridgeMessage) {
    if message == .ready {
      (bridgeReady, pushed) = (true, nil)
      pushComments()
    }
    guard let comments else { return }
    defer { updateToolbar() }
    switch message {
    case .ready: break
    case .selection(let selected):
      if let existing = comments.existingComment(on: selected) {
        selection = nil
        comments.show(existing.id)
      } else { selection = selected }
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
    let text = field.value.trimmed
    guard !text.isEmpty else { return }
    findID += 1
    let request = findID, view = ensureWebView(), config = WKFindConfiguration()
    (config.backwards, config.caseSensitive, config.wraps) = (backwards, false, true)
    view.find(text, configuration: config) { [weak self] result in
      guard let self, findID == request, field.value.trimmed == text else { return }
      missed = !result.matchFound
      updateToolbar()
    }
  }
}
private final class HTMLWebDelegate: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
  static let world = WKContentWorld.world(name: "omnigent-html-comments"), handlerName = "omniComments"
  private static let logger = Logger(subsystem: "com.omnigent.workspace", category: "HTMLCommentBridge")
  weak var owner: HTMLPreviewControls?
  func install(in controller: WKUserContentController) {
    guard let source = Self.source else { return }
    controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: Self.world))
    controller.add(self, contentWorld: Self.world, name: Self.handlerName)
  }
  func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
    guard let parsed = HTMLBridgeMessage.parse(message.body) else {
      Self.logger.error("Ignored a malformed HTML comment bridge message.")
      return
    }
    owner?.received(parsed)
  }
  func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
    guard navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url else { return .allow }
    try? await ExternalURLOpener.open(url)
    return .cancel
  }
  static func push(_ marks: [HTMLCommentMark], active: HTMLCommentMark?, to webView: WKWebView) {
    let activePayload: Any = active.map { mark -> [String: Any] in
      var payload = mark.payload
      payload["comment_id"] = mark.id
      return payload
    } ?? NSNull()
    webView.callAsyncJavaScript("omniComments.setComments(comments); omniComments.setActive(active);",
      arguments: ["comments": marks.map(\.payload), "active": activePayload], in: nil, in: world) { result in
      if case .failure(let error) = result { logger.error("Could not show the HTML comments: \(error.localizedDescription)") }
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
nonisolated struct HTMLSelection: Hashable, Sendable { let text: String, occurrence: Int }
nonisolated struct HTMLCommentMark: Hashable, Sendable {
  let id: String, anchor: String, occurrence: Int?
  var payload: [String: Any] {
    var payload: [String: Any] = ["id": id, "anchor_content": anchor]
    if let occurrence { payload["occ"] = occurrence }
    return payload
  }
}
nonisolated enum HTMLZoomKey: String, Sendable { case zoomIn = "in", zoomOut = "out", reset }
nonisolated enum HTMLBridgeMessage: Equatable, Sendable {
  case ready, selection(HTMLSelection), commentClick(String), selectionCleared, zoom(HTMLZoomKey)
  static func parse(_ body: Any) -> Self? {
    guard let object = body as? [String: Any], let type = object["type"] as? String else { return nil }
    switch type {
    case "ready": return .ready
    case "selection":
      guard let text = object["text"] as? String, !text.trimmed.isEmpty else { return nil }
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
