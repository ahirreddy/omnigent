internal import CoreGraphics
public import Foundation
internal import IOSurface
internal import OWLProtocol
internal import os

extension WebView {
  func hostReady() {
    guard status != .closed else { return }
    (status, createdAt, sawFirstFrame, navigationPendingCreation) = (.creating, .now, false, false)
    var fields = geometryFields().u64(.profileID, profile.id).bool(.visible, isVisible).u64(.popupPolicy, popupPolicy.wire.rawValue)
    if let navigationRules { fields = fields.string(.rules, navigationRules.json) }
    if let target = url ?? requestedURL { fields = fields.string(.URL, target.absoluteString) }
    do { try session.post(.viewCreate, target: id, fields) } catch { (status, lastError) = (.unavailable(error), error) }
    changed()
  }
  func hostBecameUnavailable(_ error: WebLayerError?) {
    guard status != .closed else { return }
    layerHost.reset()
    isLoading = false
    finishFind(FindResult(matchCount: 0, activeMatch: nil))
    withdrawPrompts(reason: "The Chromium web host stopped.")
    if let error { (status, lastError) = (.unavailable(error), error) } else { status = .waitingForHost }
    changed()
  }
  func handleHostError(_ error: WebLayerError, code: UInt64) {
    lastError = error
    if code == OWLHostErrorCode.viewCreateFailed.rawValue || code == OWLHostErrorCode.unknownProfile.rawValue { status = .unavailable(error) }
    changed()
  }
  func handle(_ message: IncomingMessage) {
    guard let kind = message.kind else {
      Logger.view.error("View \(self.id) got unknown message \(message.kindValue).")
      return
    }
    if kind == .agentDragIntercepted {
      agentDragCapture?.event = message.fields.string(.JSON) ?? ""
      return
    }
    if handleRendering(kind, message) { return }
    if handleNavigation(kind, message.fields) || handlePageEvent(kind, message.fields) || handleBrowserUI(kind, message.fields)
      || handleBrowsing(kind, message.fields) || handleSignIn(kind, message.fields) {
      changed()
      return
    }
    Logger.view.error("View \(self.id) got unexpected message \(message.kindValue).")
  }
  private func handleNavigation(_ kind: OWLMessageKind, _ fields: WireDecoder) -> Bool {
    switch kind {
    case .viewCreated: viewCreated()
    case .urlChanged: url = fields.url(.URL)
    case .titleChanged: title = fields.string(.title) ?? ""
    case .loadingState:
      let loading = fields.bool(.isLoading)
      if loading, !isLoading { lastError = nil }
      (isLoading, canGoBack, canGoForward) = (loading, fields.bool(.canGoBack), fields.bool(.canGoForward))
    case .loadProgress: estimatedProgress = fields.double(.progress) ?? 0
    case .loadError: recordLoadError(fields)
    case .viewClosed:
      if status != .closed {
        status = .closed
        session.unregister(self)
      }
    default: return false
    }
    return true
  }
  private func recordLoadError(_ fields: WireDecoder) {
    let (failedURL, code) = (fields.url(.URL), Int(fields.i64(.errorCode) ?? 0))
    if code == Self.netErrorAborted, case .navigationBlocked = lastError { return }
    lastError = code == Self.netErrorAborted ? .navigationCancelled(url: failedURL) : .navigationFailed(url: failedURL, code: code, message: fields.string(.text) ?? "")
  }
  private func handlePageEvent(_ kind: OWLMessageKind, _ fields: WireDecoder) -> Bool {
    switch kind {
    case .rendererGone:
      let term = RendererTermination(status: fields.i64(.status) ?? 0, code: fields.i64(.errorCode) ?? 0, hostMessage: fields.string(.message) ?? "")
      Logger.view.error("View \(self.id)'s renderer ended: status \(term.status), code \(term.code).")
      lastError = .rendererTerminated(term.summary)
      onEvent?(.rendererTerminated(term.summary))
    case .downloadBlocked:
      let blocked = fields.url(.URL)
      lastError = .downloadBlocked(url: blocked)
      onEvent?(.downloadBlocked(blocked))
    case .featureBlocked: reportFeatureBlocked(fields.string(.feature) ?? "A browser feature", detail: fields.string(.message) ?? "")
    case .cursorChanged: cursor = WebCursor(wire: fields.u64(.cursor) ?? 0)
    case .layerContext:
      guard let contextID = fields.u64(.contextID) else {
        lastError = .renderingUnavailable("LayerContext carried no context ID.")
        return true
      }
      do throws(WebLayerError) { try layerHost.attachRemoteContext(UInt32(truncatingIfNeeded: contextID)) } catch { lastError = error }
    default: return false
    }
    return true
  }
  private func handleRendering(_ kind: OWLMessageKind, _ message: IncomingMessage) -> Bool {
    let fields = message.fields
    switch kind {
    case .frame: presentFrame(message)
    case .presented: recordFrameMetrics(fields, presentedNanos: fields.u64(.presentedNanos) ?? fields.u64(.hostTimestampNanos) ?? 0)
    case .healthReport: session.noteHostReport(fields, view: self)
    case .popupVisibility: if let released = layerHost.setPopupVisible(fields.bool(.visible)) { acknowledge(released) }
    case .findResult:
      if fields.bool(.finalUpdate) {
        let count = Int(fields.i64(.count) ?? 0)
        finishFind(FindResult(matchCount: count, activeMatch: count > 0 ? Int(fields.i64(.activeMatch) ?? 0) : nil))
      }
    case .keyUnhandled: renderer.handleUnhandledKey(fields)
    default: return false
    }
    return true
  }
  private func viewCreated() {
    status = .live
    sendIfLive(.viewResize, geometryFields())
    sendIfLive(.viewVisibility, WireEncoder().bool(.visible, isVisible))
    if isFocused { sendIfLive(.viewFocus, WireEncoder().bool(.focused, true)) }
    if zoomLevel != 0 { sendIfLive(.setZoom, WireEncoder().double(.zoomLevel, zoomLevel)) }
    if isAudioMuted { sendMuted() }
    sendPolicies()
    if navigationPendingCreation, let requestedURL {
      navigationPendingCreation = false
      send(.navigate, WireEncoder().string(.URL, requestedURL.absoluteString))
    }
  }
  private func presentFrame(_ message: IncomingMessage) {
    let fields = message.fields
    guard let port = message.port, let surfaceID = fields.u64(.surfaceIndex), let width = fields.u64(.pixelWidth), let height = fields.u64(.pixelHeight) else {
      lastError = .renderingUnavailable("A frame arrived without its surface.")
      changed()
      return
    }
    guard let surface = IOSurfaceLookupFromMachPort(port.name) else {
      lastError = .renderingUnavailable("The frame's IOSurface port could not be opened.")
      changed()
      return
    }
    let frame = SurfaceFrame(surface: surface, surfaceID: UInt32(truncatingIfNeeded: surfaceID), layer: OWLLayer(rawValue: fields.u64(.layer) ?? 0) ?? .page, pixelSize: CGSize(width: Double(width), height: Double(height)), scale: fields.double(.scale) ?? scale, popupOrigin: CGPoint(x: fields.double(.X) ?? 0, y: fields.double(.Y) ?? 0), popupVisible: fields.bool(.visible))
    for released in layerHost.present(frame) { acknowledge(released) }
    recordFrameMetrics(fields, presentedNanos: clock_gettime_nsec_np(CLOCK_UPTIME_RAW))
  }
  private func recordFrameMetrics(_ fields: WireDecoder, presentedNanos: UInt64) {
    let paint = fields.u64(.hostTimestampNanos) ?? presentedNanos
    if let total = fields.u64(.droppedFrames), total != statistics.framesDropped {
      let added = total &- exchange(&statistics.framesDropped, total)
      let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
      if total > 0, now &- statistics.droppedFramesLoggedAt > 1_000_000_000 {
        statistics.droppedFramesLoggedAt = now
        Logger.view.notice("View \(self.id): the host dropped \(added) frame(s), \(total) in all.")
      }
    }
    statistics.record(latency: Double(presentedNanos &- paint) / 1000, copy: Double(fields.u64(.hostBlitNanos) ?? 0) / 1000)
    noteFrame()
    if !exchange(&sawFirstFrame, true) { onEvent?(.firstFramePresented(ContinuousClock.now - createdAt)) }
  }
  private func acknowledge(_ surfaceID: UInt32) { sendIfLive(.frameAck, WireEncoder().u64(.surfaceIndex, UInt64(surfaceID))) }
  func reportFeatureBlocked(_ feature: String, detail: String, eventDetail: String? = nil) {
    lastError = .featureBlocked(feature: feature, detail: detail)
    onEvent?(.featureBlocked(feature: feature, detail: eventDetail ?? detail))
  }
}
struct WebDragStart {
  let data: WebDragData
  let operations: WebDragOperations
  let location: CGPoint
  let image: Data?
}
extension WebView {
  private func handleBrowserUI(_ kind: OWLMessageKind, _ fields: WireDecoder) -> Bool {
    if handlePromptRequest(kind, fields) { return true }
    switch kind {
    case .promptCancelled: withdrawPrompt(id: fields.u64(.promptID) ?? 0, reason: fields.string(.reason) ?? "Withdrawn by the host.")
    case .downloadUpdated: session.downloads.update(fields)
    case .popupBlocked: recordPopupBlocked(fields)
    case .navigationBlocked:
      let (url, reason) = (fields.url(.URL), fields.string(.reason) ?? "Blocked by the navigation rules.")
      lastError = .navigationBlocked(url: url, reason: reason)
      onEvent?(.navigationBlocked(url: url, reason: reason))
    case .imeCompositionChanged: compositionCharacterRects = Self.rects(fields.string(.rects) ?? "[]")
    case .textSelectionChanged: updateTextSelection(fields)
    case .startDrag: startDrag(fields)
    case .dragCursor: dragOperation = WebDragOperations(rawValue: fields.u64(.dragOperations) ?? 0)
    default: return false
    }
    return true
  }
  private func recordPopupBlocked(_ fields: WireDecoder) {
    let blocked = WebBlockedPopup(url: fields.url(.URL), disposition: WebPopupDisposition(wire: fields.u64(.disposition) ?? 0), userGesture: fields.bool(.userGesture), reason: fields.string(.reason) ?? "Blocked by the popup policy.")
    onEvent?(.popupBlocked(blocked))
    if let uiDelegate { uiDelegate.webView(self, didBlock: blocked) } else { lastError = .popupBlocked(url: blocked.url, reason: blocked.reason) }
  }
  private func updateTextSelection(_ fields: WireDecoder) {
    selectedText = fields.string(.text) ?? ""
    let (start, end) = (Int(fields.i64(.rangeStart) ?? 0), Int(fields.i64(.rangeEnd) ?? 0))
    let (length, overflowed) = end.subtractingReportingOverflow(start)
    selectedRange = NSRange(location: start, length: end < start ? 0 : (overflowed ? .max : length))
  }
  private static let promptMakers: [OWLMessageKind: @MainActor (UInt64, WebView, WireDecoder) throws(WebLayerError) -> WebPrompt] = [
    .jsDialog: { .dialog(WebDialogRequest(id: $0, webView: $1, fields: $2)) },
    .permissionRequest: { .permission(WebPermissionRequest(id: $0, webView: $1, fields: $2)) },
    .fileChooser: { id, view, fields throws(WebLayerError) in .fileChooser(try WebFileChooserRequest(id: id, webView: view, fields: fields)) },
    .downloadRequest: { .download(WebDownloadRequest(id: $0, webView: $1, fields: $2)) },
    .authRequest: { .authentication(WebAuthRequest(id: $0, webView: $1, fields: $2)) },
    .certificateError: { .certificateError(WebCertificateErrorRequest(id: $0, webView: $1, fields: $2)) },
    .contextMenu: { id, view, fields throws(WebLayerError) in .contextMenu(try WebContextMenu(id: id, webView: view, fields: fields)) },
    .colorChooser: { .color(WebColorRequest(id: $0, webView: $1, fields: $2)) },
  ]
  private func handlePromptRequest(_ kind: OWLMessageKind, _ fields: WireDecoder) -> Bool {
    guard let make = Self.promptMakers[kind] else { return false }
    do throws(WebLayerError) {
      let prompt = try make(fields.u64(.promptID) ?? 0, self, fields)
      pendingPrompts.append(prompt)
      if let uiDelegate { uiDelegate.webView(self, didRequest: prompt) }
      else { reportFeatureBlocked(prompt.denyByDefault(), detail: "No WebViewUIDelegate is set for view \(self.id).") }
    } catch {
      Logger.view.error("View \(self.id) got a malformed prompt \(kind.rawValue): \(error.localizedDescription, privacy: .public)")
      lastError = error
    }
    return true
  }
  func promptFinished(_ request: WebPromptRequest) {
    pendingPrompts.removeAll { $0.request === request }
    changed()
  }
  private func withdrawPrompt(id: UInt64, reason: String) {
    guard let prompt = pendingPrompts.first(where: { $0.id == id }) else { return }
    prompt.request.withdraw(reason: reason)
    pendingPrompts.removeAll { $0.id == id }
    uiDelegate?.webView(self, didCancel: prompt, reason: reason)
  }
  func withdrawPrompts(reason: String) { for prompt in pendingPrompts { withdrawPrompt(id: prompt.id, reason: reason) } }
  func sendPolicies() {
    guard status == .live, session.supportsBrowserUI else { return }
    send(.setPopupPolicy, WireEncoder().u64(.popupPolicy, popupPolicy.wire.rawValue))
    send(.setNavigationRules, navigationRules.map { WireEncoder().string(.rules, $0.json) } ?? WireEncoder())
  }
  func didOpen(_ popup: WebPopup) {
    guard let uiDelegate else {
      popup.webView.close()
      reportFeatureBlocked("Popup", detail: "No WebViewUIDelegate adopted the popup for \(popup.targetURL?.absoluteString ?? "a page").")
      return
    }
    uiDelegate.webView(self, didOpen: popup)
  }
  private func startDrag(_ fields: WireDecoder) {
    let data: WebDragData
    do throws(WebLayerError) { data = try WireJSON.decode(WebDragData.self, fields.string(.dragData) ?? "{}", field: "DragData") } catch {
      lastError = error
      renderer.dragSourceEnded(at: .zero, operation: [])
      return
    }
    let start = WebDragStart(data: data, operations: WebDragOperations(rawValue: fields.u64(.dragOperations) ?? 0), location: CGPoint(x: fields.double(.X) ?? 0, y: fields.double(.Y) ?? 0), image: fields.data(.image))
    onEvent?(.dragStarted(data))
    if let onStartDrag { onStartDrag(start) } else { renderer.dragSourceEnded(at: start.location, operation: []) }
  }
  private static func rects(_ json: String) -> [CGRect] {
    do { return try JSONDecoder().decode([[Double]].self, from: Data(json.utf8)).compactMap { $0.count == 4 ? CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) : nil } }
    catch {
      Logger.view.error("ImeCompositionChanged carried malformed Rects \(json, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return []
    }
  }
  func noteInput(_ input: OWLInputClass) { freeze.noteInput(input, sent: status == .live, now: session.uptimeNanos()) }
  func noteInputDelivery(happened: TimeInterval) {
    guard happened > 0, happened < 1e9 else { return }
    let now = session.uptimeNanos()
    guard let late = freeze.noteDelivery(happened: UInt64(happened * 1e9), now: now) else { return }
    session.logFreeze("kind=client-input-late view=\(id) late_ms=\(late.milliseconds) late_inputs=\(late.count) worst_ms=\(late.worstMilliseconds) " + session.freezeStateText(now: now))
  }
  func noteFrame() { freeze.noteFrame(now: session.uptimeNanos()) }
  func freezeTick(now: UInt64) {
    switch freeze.tick(now: now) {
    case .quiet: break
    case .stalled(let millis, let line): session.logFreeze("kind=client-stall view=\(id) stalled_ms=\(millis) line=\(line) " + freezeStateText(now: now) + " " + session.freezeStateText(now: now))
    case .recovered(let millis): session.logFreeze("kind=client-recovered view=\(id) stalled_ms=\(millis) frames=\(freeze.frames)")
    }
    guard !rendersOffscreen else { return }
    switch freeze.tickUnseen(now: now, showable: layerHost.isShowable && surfaceState?().inWindow == true) {
    case .quiet: break
    case .stalled(let millis, _): session.logFreeze("kind=client-frames-unseen view=\(id) unseen_ms=\(millis) layer=\(layerHost.stateText) " + freezeStateText(now: now))
    case .recovered(let millis): session.logFreeze("kind=client-frames-seen view=\(id) unseen_ms=\(millis)")
    }
  }
  func freezeStateText(now: UInt64) -> String {
    let report = lastHostReport.map { "\($0.kindName),age_ms:\(Self.ageMilliseconds(now, $0.receivedNanos))" }
    return [
      "waiting=\(freeze.waitingText)", "sent=\(freeze.inputsSent)", "unsent=\(freeze.inputsUnsent)", "frames=\(freeze.frames)",
      "frame_age_ms=\(Self.ageMilliseconds(now, freeze.lastFrameNanos))", "input_age_ms=\(Self.ageMilliseconds(now, freeze.lastInputNanos))",
      "status=\(freezeStatusName)", "told_host=visible:\(isVisible ? 1 : 0),focused:\(isFocused ? 1 : 0)", "loading=\(isLoading ? 1 : 0)",
      "prompts=\(pendingPrompts.count)", "size=\(Int(size.width))x\(Int(size.height))@\(scale)", "site=\(freezeSite)",
      "mode=\(layerHost.mode?.rawValue ?? "none")", "surface=\(surfaceState?().text ?? "none")", "view_report=\(report ?? "none")",
    ].joined(separator: " ")
  }
  nonisolated static func ageMilliseconds(_ now: UInt64, _ then: UInt64) -> Int64 { then == 0 ? -1 : (now > then ? Int64((now - then) / 1_000_000) : 0) }
  private var freezeSite: String {
    guard let url else { return "-" }
    return String((url.host() ?? url.scheme.map { "\($0):" } ?? "-").unicodeScalars.filter { Self.siteCharacters.contains($0) }.prefix(63))
  }
  private nonisolated static let siteCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-:_[]")
  private var freezeStatusName: String {
    switch status {
    case .waitingForHost: "waiting-for-host"
    case .creating: "creating"
    case .live: "live"
    case .unavailable: "unavailable"
    case .closed: "closed"
    }
  }
  func logFreezeTransition(_ what: String) { session.logFreeze("kind=client-\(what) view=\(id) status=\(freezeStatusName) surface=\(surfaceState?().text ?? "none")") }
}
extension WebPrompt {
  fileprivate func denyByDefault() -> String {
    let (name, deny): (String, () -> Void) = switch self {
    case .dialog(let req): ("JavaScript dialog", req.cancel)
    case .permission(let req): ("Permission prompt", req.deny)
    case .fileChooser(let req): ("File chooser", req.cancel)
    case .download(let req): ("Download", req.cancel)
    case .authentication(let req): ("HTTP authentication", req.cancel)
    case .certificateError(let req): ("Certificate error", req.cancel)
    case .contextMenu(let req): ("Context menu", req.dismiss)
    case .color(let req): ("Color chooser", req.cancel)
    }
    deny()
    return name
  }
}
