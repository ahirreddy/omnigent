internal import CoreGraphics
public import Foundation
internal import IOSurface
internal import OWLProtocol
internal import os

/// Session callbacks and host events.
extension WebView {
  func hostReady() {
    guard status != .closed else { return }
    status = .creating
    createdAt = .now
    sawFirstFrame = false
    let target = url ?? requestedURL
    navigationPendingCreation = false
    var fields = geometryFields()
      .u64(.profileID, profile.id)
      .bool(.visible, isVisible)
      .u64(.popupPolicy, popupPolicy.wire.rawValue)
    if let navigationRules { fields = fields.string(.rules, navigationRules.json) }
    if let target { fields = fields.string(.URL, target.absoluteString) }
    do {
      try session.post(.viewCreate, target: id, fields)
    } catch {
      status = .unavailable(error)
      lastError = error
    }
    changed()
  }

  func hostBecameUnavailable(_ error: WebLayerError?) {
    guard status != .closed else { return }
    layerHost.reset()
    isLoading = false
    finishFind(FindResult(matchCount: 0, activeMatch: nil))
    withdrawPrompts(reason: "The Chromium web host stopped.")
    if let error {
      status = .unavailable(error)
      lastError = error
    } else {
      status = .waitingForHost
    }
    changed()
  }

  func handleHostError(_ error: WebLayerError, code: UInt64) {
    lastError = error
    if code == OWLHostErrorCode.viewCreateFailed.rawValue
      || code == OWLHostErrorCode.unknownProfile.rawValue
    {
      status = .unavailable(error)
    }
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
    if handleNavigation(kind, message.fields) || handlePageEvent(kind, message.fields)
      || handleBrowserUI(kind, message.fields) || handleBrowsing(kind, message.fields)
      || handleSignIn(kind, message.fields)
    {
      changed()
      return
    }
    Logger.view.error("View \(self.id) got unexpected message \(message.kindValue).")
  }

  private func handleNavigation(_ kind: OWLMessageKind, _ fields: WireDecoder) -> Bool {
    switch kind {
    case .viewCreated:
      viewCreated()
    case .urlChanged:
      url = fields.url(.URL)
    case .titleChanged:
      title = fields.string(.title) ?? ""
    case .loadingState:
      let loading = fields.bool(.isLoading)
      if loading, !isLoading { lastError = nil }
      isLoading = loading
      canGoBack = fields.bool(.canGoBack)
      canGoForward = fields.bool(.canGoForward)
    case .loadProgress:
      estimatedProgress = fields.double(.progress) ?? 0
    case .loadError:
      loadFailed(fields)
    case .viewClosed:
      if status != .closed {
        status = .closed
        session.unregister(self)
      }
    default:
      return false
    }
    return true
  }

  private func loadFailed(_ fields: WireDecoder) {
    let failedURL = fields.url(.URL)
    let code = Int(fields.i64(.errorCode) ?? 0)
    if code == Self.netErrorAborted, case .navigationBlocked = lastError {
      return  // Keep the navigation rule block reason rather than a plain cancellation.
    }
    lastError =
      code == Self.netErrorAborted
      ? .navigationCancelled(url: failedURL)
      : .navigationFailed(url: failedURL, code: code, message: fields.string(.text) ?? "")
  }

  private func handlePageEvent(_ kind: OWLMessageKind, _ fields: WireDecoder) -> Bool {
    switch kind {
    case .rendererGone:
      let termination = RendererTermination(
        status: fields.i64(.status) ?? 0, code: fields.i64(.errorCode) ?? 0,
        hostMessage: fields.string(.message) ?? "")
      Logger.view.error(
        "View \(self.id)'s renderer ended: status \(termination.status), code \(termination.code).")
      let detail = termination.summary
      lastError = .rendererTerminated(detail)
      onEvent?(.rendererTerminated(detail))
    case .downloadBlocked:
      let blocked = fields.url(.URL)
      lastError = .downloadBlocked(url: blocked)
      onEvent?(.downloadBlocked(blocked))
    case .featureBlocked:
      reportFeatureBlocked(
        fields.string(.feature) ?? "A browser feature", detail: fields.string(.message) ?? "")
    case .cursorChanged:
      cursor = WebCursor(wire: fields.u64(.cursor) ?? 0)
    case .layerContext:
      attachRemoteContext(fields)
    default:
      return false
    }
    return true
  }

  /// Frequent messages that change no observable state.
  private func handleRendering(_ kind: OWLMessageKind, _ message: IncomingMessage) -> Bool {
    let fields = message.fields
    switch kind {
    case .frame:
      presentFrame(message)
    case .presented:
      recordPresented(fields)
    case .healthReport:
      session.noteHostReport(fields, view: self)
    case .popupVisibility:
      if let released = layerHost.setPopupVisible(fields.bool(.visible)) { acknowledge(released) }
    case .findResult:
      if fields.bool(.finalUpdate) {
        let count = Int(fields.i64(.count) ?? 0)
        let active = Int(fields.i64(.activeMatch) ?? 0)
        finishFind(FindResult(matchCount: count, activeMatch: count > 0 ? active : nil))
      }
    case .keyUnhandled:
      renderer.handleUnhandledKey(fields)
    default:
      return false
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

  private func attachRemoteContext(_ fields: WireDecoder) {
    guard let contextID = fields.u64(.contextID) else {
      lastError = .renderingUnavailable("LayerContext carried no context ID.")
      return
    }
    do throws(WebLayerError) {
      try layerHost.attachRemoteContext(UInt32(truncatingIfNeeded: contextID))
    } catch {
      lastError = error
    }
  }

  private func presentFrame(_ message: IncomingMessage) {
    let fields = message.fields
    guard let port = message.port, let surfaceID = fields.u64(.surfaceIndex),
      let width = fields.u64(.pixelWidth), let height = fields.u64(.pixelHeight)
    else {
      lastError = .renderingUnavailable("A frame arrived without its surface.")
      changed()
      return
    }
    guard let surface = IOSurfaceLookupFromMachPort(port.name) else {
      lastError = .renderingUnavailable("The frame's IOSurface port could not be opened.")
      changed()
      return
    }
    let frame = SurfaceFrame(
      surface: surface, surfaceID: UInt32(truncatingIfNeeded: surfaceID),
      layer: OWLLayer(rawValue: fields.u64(.layer) ?? 0) ?? .page,
      pixelSize: CGSize(width: Double(width), height: Double(height)),
      scale: fields.double(.scale) ?? scale,
      popupOrigin: CGPoint(x: fields.double(.X) ?? 0, y: fields.double(.Y) ?? 0),
      popupVisible: fields.bool(.visible))
    for released in layerHost.present(frame) { acknowledge(released) }
    recordFrameMetrics(fields, presentedNanos: clock_gettime_nsec_np(CLOCK_UPTIME_RAW))
  }

  private func recordPresented(_ fields: WireDecoder) {
    let paint = fields.u64(.hostTimestampNanos) ?? 0
    recordFrameMetrics(fields, presentedNanos: fields.u64(.presentedNanos) ?? paint)
  }

  private func recordFrameMetrics(_ fields: WireDecoder, presentedNanos: UInt64) {
    let paint = fields.u64(.hostTimestampNanos) ?? presentedNanos
    noteDroppedFrames(fields.u64(.droppedFrames))
    statistics.record(
      latency: Double(presentedNanos &- paint) / 1000,
      copy: Double(fields.u64(.hostBlitNanos) ?? 0) / 1000)
    noteFrame()
    if !sawFirstFrame {
      sawFirstFrame = true
      onEvent?(.firstFramePresented(ContinuousClock.now - createdAt))
    }
  }

  private func noteDroppedFrames(_ total: UInt64?) {
    guard let total, total != statistics.framesDropped else { return }
    let added = total &- statistics.framesDropped
    statistics.framesDropped = total
    let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    guard total > 0, now &- statistics.droppedFramesLoggedAt > 1_000_000_000 else { return }
    statistics.droppedFramesLoggedAt = now
    Logger.view.notice("View \(self.id): the host dropped \(added) frame(s), \(total) in all.")
  }

  private func acknowledge(_ surfaceID: UInt32) {
    sendIfLive(.frameAck, WireEncoder().u64(.surfaceIndex, UInt64(surfaceID)))
  }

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

/// Protocol 1.1 host requests: prompts, popups, policies, IME state, and drags.
extension WebView {
  private func handleBrowserUI(_ kind: OWLMessageKind, _ fields: WireDecoder) -> Bool {
    if handlePromptRequest(kind, fields) { return true }
    switch kind {
    case .promptCancelled:
      withdrawPrompt(
        id: fields.u64(.promptID) ?? 0, reason: fields.string(.reason) ?? "Withdrawn by the host.")
    case .downloadUpdated:
      session.downloads.update(fields)
    case .popupBlocked:
      popupBlocked(fields)
    case .navigationBlocked:
      let url = fields.url(.URL)
      let reason = fields.string(.reason) ?? "Blocked by the navigation rules."
      lastError = .navigationBlocked(url: url, reason: reason)
      onEvent?(.navigationBlocked(url: url, reason: reason))
    case .imeCompositionChanged:
      compositionCharacterRects = Self.rects(fields.string(.rects) ?? "[]")
    case .textSelectionChanged:
      selectedText = fields.string(.text) ?? ""
      let start = Int(fields.i64(.rangeStart) ?? 0)
      let end = Int(fields.i64(.rangeEnd) ?? 0)
      let (length, overflowed) = end.subtractingReportingOverflow(start)
      selectedRange = NSRange(
        location: start, length: end < start ? 0 : (overflowed ? .max : length))
    case .startDrag:
      startDrag(fields)
    case .dragCursor:
      dragOperation = WebDragOperations(rawValue: fields.u64(.dragOperations) ?? 0)
    default:
      return false
    }
    return true
  }

  private func handlePromptRequest(_ kind: OWLMessageKind, _ fields: WireDecoder) -> Bool {
    let id = fields.u64(.promptID) ?? 0
    do throws(WebLayerError) {
      switch kind {
      case .jsDialog: present(.dialog(WebDialogRequest(id: id, webView: self, fields: fields)))
      case .permissionRequest:
        present(.permission(WebPermissionRequest(id: id, webView: self, fields: fields)))
      case .fileChooser:
        present(.fileChooser(try WebFileChooserRequest(id: id, webView: self, fields: fields)))
      case .downloadRequest:
        present(.download(WebDownloadRequest(id: id, webView: self, fields: fields)))
      case .authRequest:
        present(.authentication(WebAuthRequest(id: id, webView: self, fields: fields)))
      case .certificateError:
        present(
          .certificateError(WebCertificateErrorRequest(id: id, webView: self, fields: fields)))
      case .contextMenu:
        present(.contextMenu(try WebContextMenu(id: id, webView: self, fields: fields)))
      case .colorChooser: present(.color(WebColorRequest(id: id, webView: self, fields: fields)))
      default: return false
      }
    } catch {
      Logger.view.error(
        "View \(self.id) got a malformed prompt \(kind.rawValue): \(error.localizedDescription, privacy: .public)"
      )
      lastError = error
    }
    return true
  }

  private func present(_ prompt: WebPrompt) {
    pendingPrompts.append(prompt)
    guard let uiDelegate else {
      denyWithoutDelegate(prompt)
      return
    }
    uiDelegate.webView(self, didRequest: prompt)
  }

  private func denyWithoutDelegate(_ prompt: WebPrompt) {
    let feature = prompt.denyByDefault()
    reportFeatureBlocked(feature, detail: "No WebViewUIDelegate is set for view \(id).")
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

  func withdrawPrompts(reason: String) {
    for prompt in pendingPrompts { withdrawPrompt(id: prompt.id, reason: reason) }
  }

  func sendPolicies() {
    guard status == .live, session.supportsBrowserUI else { return }
    send(.setPopupPolicy, WireEncoder().u64(.popupPolicy, popupPolicy.wire.rawValue))
    var rules = WireEncoder()
    if let navigationRules { rules = rules.string(.rules, navigationRules.json) }
    send(.setNavigationRules, rules)
  }

  func didOpen(_ popup: WebPopup) {
    guard let uiDelegate else {
      popup.webView.close()
      reportFeatureBlocked(
        "Popup",
        detail:
          "No WebViewUIDelegate adopted the popup for \(popup.targetURL?.absoluteString ?? "a page")."
      )
      return
    }
    uiDelegate.webView(self, didOpen: popup)
  }

  private func popupBlocked(_ fields: WireDecoder) {
    let blocked = WebBlockedPopup(
      url: fields.url(.URL),
      disposition: WebPopupDisposition(wire: fields.u64(.disposition) ?? 0),
      userGesture: fields.bool(.userGesture),
      reason: fields.string(.reason) ?? "Blocked by the popup policy.")
    onEvent?(.popupBlocked(blocked))
    if let uiDelegate {
      uiDelegate.webView(self, didBlock: blocked)
    } else {
      lastError = .popupBlocked(url: blocked.url, reason: blocked.reason)
    }
  }

  private func startDrag(_ fields: WireDecoder) {
    let data: WebDragData
    do throws(WebLayerError) {
      data = try WireJSON.decode(
        WebDragData.self, fields.string(.dragData) ?? "{}", field: "DragData")
    } catch {
      lastError = error
      renderer.dragSourceEnded(at: .zero, operation: [])
      return
    }
    let start = WebDragStart(
      data: data, operations: WebDragOperations(rawValue: fields.u64(.dragOperations) ?? 0),
      location: CGPoint(x: fields.double(.X) ?? 0, y: fields.double(.Y) ?? 0),
      image: fields.data(.image))
    onEvent?(.dragStarted(data))
    guard let onStartDrag else {
      renderer.dragSourceEnded(at: start.location, operation: [])
      return
    }
    onStartDrag(start)
  }

  private static func rects(_ json: String) -> [CGRect] {
    let values: [[Double]]
    do {
      values = try JSONDecoder().decode([[Double]].self, from: Data(json.utf8))
    } catch {
      Logger.view.error(
        "ImeCompositionChanged carried malformed Rects \(json, privacy: .public): \(error.localizedDescription, privacy: .public)"
      )
      return []
    }
    return values.compactMap { value in
      value.count == 4 ? CGRect(x: value[0], y: value[1], width: value[2], height: value[3]) : nil
    }
  }

  // MARK: Freeze diagnostics

  func noteInput(_ input: OWLInputClass) {
    freeze.noteInput(input, sent: status == .live, now: session.uptimeNanos())
  }

  func noteInputDelivery(happened: TimeInterval) {
    guard happened > 0, happened < 1e9 else { return }
    let now = session.uptimeNanos()
    guard let late = freeze.noteDelivery(happened: UInt64(happened * 1e9), now: now) else {
      return
    }
    session.logFreeze(
      "kind=client-input-late view=\(id) late_ms=\(late.milliseconds) "
        + "late_inputs=\(late.count) worst_ms=\(late.worstMilliseconds) "
        + session.freezeStateText(now: now))
  }

  func noteFrame() { freeze.noteFrame(now: session.uptimeNanos()) }

  func freezeTick(now: UInt64) {
    switch freeze.tick(now: now) {
    case .quiet:
      break
    case .stalled(let milliseconds, let line):
      session.logFreeze(
        "kind=client-stall view=\(id) stalled_ms=\(milliseconds) line=\(line) "
          + freezeStateText(now: now) + " " + session.freezeStateText(now: now))
    case .recovered(let milliseconds):
      session.logFreeze(
        "kind=client-recovered view=\(id) stalled_ms=\(milliseconds) frames=\(freeze.frames)")
    }
    checkFramesAreSeen(now: now)
  }

  private func checkFramesAreSeen(now: UInt64) {
    guard !rendersOffscreen else { return }
    let showable = layerHost.isShowable && surfaceState?().inWindow == true
    switch freeze.tickUnseen(now: now, showable: showable) {
    case .quiet:
      break
    case .stalled(let milliseconds, _):
      session.logFreeze(
        "kind=client-frames-unseen view=\(id) unseen_ms=\(milliseconds) "
          + "layer=\(layerHost.stateText) " + freezeStateText(now: now))
    case .recovered(let milliseconds):
      session.logFreeze("kind=client-frames-seen view=\(id) unseen_ms=\(milliseconds)")
    }
  }

  func freezeStateText(now: UInt64) -> String {
    let surface = surfaceState?().text ?? "none"
    let report = lastHostReport.map {
      "\($0.kindName),age_ms:\(Self.ageMilliseconds(now, $0.receivedNanos))"
    }
    return [
      "waiting=\(freeze.waitingText)", "sent=\(freeze.inputsSent)",
      "unsent=\(freeze.inputsUnsent)", "frames=\(freeze.frames)",
      "frame_age_ms=\(Self.ageMilliseconds(now, freeze.lastFrameNanos))",
      "input_age_ms=\(Self.ageMilliseconds(now, freeze.lastInputNanos))",
      "status=\(freezeStatusName)",
      "told_host=visible:\(isVisible ? 1 : 0),focused:\(isFocused ? 1 : 0)",
      "loading=\(isLoading ? 1 : 0)", "prompts=\(pendingPrompts.count)",
      "size=\(Int(size.width))x\(Int(size.height))@\(scale)", "site=\(freezeSite)",
      "mode=\(layerHost.mode?.rawValue ?? "none")", "surface=\(surface)",
      "view_report=\(report ?? "none")",
    ].joined(separator: " ")
  }

  nonisolated static func ageMilliseconds(_ now: UInt64, _ then: UInt64) -> Int64 {
    guard then != 0 else { return -1 }
    return now > then ? Int64((now - then) / 1_000_000) : 0
  }

  private var freezeSite: String {
    guard let url else { return "-" }
    let site = url.host() ?? url.scheme.map { "\($0):" } ?? "-"
    return String(site.unicodeScalars.filter { Self.siteCharacters.contains($0) }.prefix(63))
  }

  private nonisolated static let siteCharacters = CharacterSet(
    charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-:_[]")

  private var freezeStatusName: String {
    switch status {
    case .waitingForHost: "waiting-for-host"
    case .creating: "creating"
    case .live: "live"
    case .unavailable: "unavailable"
    case .closed: "closed"
    }
  }

  func logFreezeTransition(_ what: String) {
    session.logFreeze(
      "kind=client-\(what) view=\(id) status=\(freezeStatusName) "
        + "surface=\(surfaceState?().text ?? "none")")
  }
}

private extension WebPrompt {
  func denyByDefault() -> String {
    switch self {
    case .dialog(let request): request.cancel(); return "JavaScript dialog"
    case .permission(let request): request.deny(); return "Permission prompt"
    case .fileChooser(let request): request.cancel(); return "File chooser"
    case .download(let request): request.cancel(); return "Download"
    case .authentication(let request): request.cancel(); return "HTTP authentication"
    case .certificateError(let request): request.cancel(); return "Certificate error"
    case .contextMenu(let request): request.dismiss(); return "Context menu"
    case .color(let request): request.cancel(); return "Color chooser"
    }
  }
}
