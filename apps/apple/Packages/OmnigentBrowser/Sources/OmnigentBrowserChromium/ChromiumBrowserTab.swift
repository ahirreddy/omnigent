#if os(macOS)
  internal import AppKit
  internal import Foundation
  internal import OmnigentBrowser
  internal import OmnigentWebLayer
  internal import PDFKit
  final class ChromiumBrowserTab: BrowserTab {
    let engineKind = BrowserEngineKind.chromium, profile: BrowserProfile, state = BrowserTabState(), webView: WebView, platformView: BrowserPlatformView, keyboardView: BrowserPlatformView
    weak var delegate: (any BrowserTabDelegate)?
    private(set) weak var engine: ChromiumBrowserEngine?
    var prompts: [UInt64: BrowserPrompt] = [:]
    private var syncedWebViewError: WebLayerError?
    private(set) lazy var agentInput: any BrowserAgentInput = ChromiumAgentInput(webView: webView)
    var popupPolicy = BrowserPopupPolicy.requireUserGesture { didSet { webView.popupPolicy = Self.webPolicy(popupPolicy) } }
    var urlPolicy: (any BrowserURLPolicy)? { didSet { webView.navigationRules = urlPolicy.map { Self.webRules($0.rules) } } }
    static let isolatedWorldName = "omnigent-design-tools"
    var evaluatesInIsolatedWorld: Bool { true }
    var engineRestoreData: Data? { nil }
    init(profile: BrowserProfile, webView: WebView, engine: ChromiumBrowserEngine?) {
      (self.profile, self.webView, self.engine) = (profile, webView, engine)
      let layerView = WebLayerView(webView: webView)
      (platformView, keyboardView) = (layerView, layerView.keyboardView)
      (webView.uiDelegate, webView.onStateChange) = (self, { [weak self] in self?.syncState() })
      syncState()
    }
    func load(_ url: URL) { if let urlPolicy, case .deny(let reason) = urlPolicy.evaluate(url) { state.report(.navigationBlocked(url: url, reason: reason)) } else { webView.load(url) } }
    func goBack() { webView.goBack() }
    func goForward() { webView.goForward() }
    func reload() { webView.reload() }
    func reload(ignoringCache: Bool) { webView.reload(ignoringCache: ignoringCache) }
    func stopLoading() { webView.stopLoading() }
    func stopFinding() { webView.stopFinding() }
    func restoreEngineState(_ data: Data) -> Bool { false }
    private static func mapError(_ error: any Error) -> BrowserError { (error as? WebLayerError).map(convert) ?? (error as? BrowserError) ?? .notAllowed(error.localizedDescription) }
    static func mappingErrors<Value>(_ body: () throws -> Value) throws(BrowserError) -> Value { do { return try body() } catch { throw mapError(error) } }
    static func mappingAsyncErrors<Value>(_ body: () async throws -> Value) async throws(BrowserError) -> Value { do { return try await body() } catch { throw mapError(error) } }
    func evaluateJavaScript(_ script: String) async throws(BrowserError) -> BrowserScriptValue { Self.convert(try await Self.mappingAsyncErrors { try await webView.evaluateJavaScript(script) }) }
    func evaluateIsolatedJavaScript(_ script: String) async throws(BrowserError) -> BrowserScriptValue { Self.convert(try await Self.mappingAsyncErrors { try await webView.evaluateIsolatedJavaScript(script, worldName: Self.isolatedWorldName) }) }
    func takeSnapshotPNG() async throws(BrowserError) -> Data { try await Self.mappingAsyncErrors { try await webView.snapshotPNG() } }
    func find(_ text: String, forward: Bool, caseSensitive: Bool) async throws(BrowserError) -> BrowserFindResult {
      let result = try await Self.mappingAsyncErrors { try await webView.find(text, forward: forward, caseSensitive: caseSensitive) }
      return BrowserFindResult(matchFound: result.matchFound, matchCount: result.matchCount, activeMatch: result.activeMatch)
    }
    func showDevTools() throws(BrowserError) { try Self.mappingErrors { try webView.showDevTools() } }
    func setZoomFactor(_ factor: Double) {
      webView.setZoomLevel(log(max(0.01, factor)) / log(1.2))
      syncState()
    }
    func setAudioMuted(_ muted: Bool) {
      webView.setAudioMuted(muted)
      syncState()
    }
    var navigationHistory: BrowserNavigationHistory {
      if let history = webView.navigationHistory, !history.entries.isEmpty {
        return BrowserNavigationHistory(entries: history.entries.map { BrowserNavigationEntry(url: $0.url, title: $0.title) }, currentIndex: history.currentIndex)
      }
      return webView.url.map { BrowserNavigationHistory(entries: [BrowserNavigationEntry(url: $0, title: webView.title)], currentIndex: 0) } ?? .empty
    }
    func printPage() async throws(BrowserError) {
      guard let window = platformView.window else { throw .printFailed("The page is not in a window.") }
      let json = try await Self.mappingAsyncErrors { try await webView.callDevToolsMethod("Page.printToPDF", paramsJSON: #"{"printBackground":true}"#) }
      struct Result: Decodable { let data: String }
      let pdf: Data
      do {
        guard let decoded = Data(base64Encoded: try JSONDecoder().decode(Result.self, from: Data(json.utf8)).data) else { throw BrowserError.printFailed("Chromium returned PDF data that is not base64.") }
        pdf = decoded
      } catch let error as BrowserError { throw error } catch { throw .printFailed("Chromium's PDF reply is malformed: \(error.localizedDescription)") }
      guard let document = PDFDocument(data: pdf), let operation = document.printOperation(for: NSPrintInfo.shared, scalingMode: .pageScaleNone, autoRotate: true) else { throw .printFailed("The page's PDF could not be prepared for printing.") }
      // coverage:off the print sheet; the flow testPrintShowsThePrintSheet prints with Chromium
      operation.jobTitle = webView.title
      operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
      // coverage:on
    }
    func viewSourceURL() throws(BrowserError) -> URL {
      guard let url = webView.url, let source = URL(string: "view-source:\(url.absoluteString)") else { throw .invalidURL("view-source") }
      return source
    }
    func close() {
      webView.close()
      syncState()
    }
    func syncState() {
      (state.url, state.title, state.isLoading, state.estimatedProgress, state.canGoBack, state.canGoForward, state.isClosed, state.faviconURL, state.isAudible, state.isMuted, state.zoomFactor) = (
        webView.url, webView.title, webView.isLoading, webView.estimatedProgress, webView.canGoBack, webView.canGoForward,
        webView.status == .closed, webView.faviconURLs.first, webView.isAudible, webView.isAudioMuted, pow(1.2, webView.zoomLevel))
      if webView.lastError != syncedWebViewError {
        if let next = webView.lastError { state.lastError = Self.convert(next) }
        else if state.lastError == syncedWebViewError.map(Self.convert) { state.lastError = nil }
        syncedWebViewError = webView.lastError
      }
    }
    static func webPolicy(_ policy: BrowserPopupPolicy) -> WebPopupPolicy { policy == .allow ? .allow : policy == .block ? .block : .requireUserGesture }
    static func webRules(_ rules: BrowserURLRules) -> WebNavigationRules { WebNavigationRules(schemes: rules.schemes, allow: rules.allow, deny: rules.deny, blockPrivateAddresses: rules.blockPrivateAddresses, allowLoopback: rules.allowLoopback) }
    static func convert(_ value: WebScriptValue) -> BrowserScriptValue {
      switch value {
      case .undefined: .undefined
      case .null: .null
      case .bool(let bool): .bool(bool)
      case .number(let number): .number(number)
      case .string(let string): .string(string)
      case .array(let array): .array(array.map(convert))
      case .object(let object): .object(object.mapValues(convert))
      }
    }
    // swiftlint:disable:next cyclomatic_complexity
    static func convert(_ error: WebLayerError) -> BrowserError {
      let reason = error.localizedDescription
      return switch error {
      case .hostNotBundled: .engineNotBundled(.chromium, reason: reason)
      case .launchFailed, .channelFailed, .handshakeFailed, .protocolMismatch, .hostInitializationFailed, .hostTimedOut, .renderingUnavailable: .engineFailedToStart(.chromium, reason: reason)
      case .hostExited, .hostUnresponsive: .engineStopped(.chromium, reason: reason)
      case .hostError, .invalidArgument: .engineError(.chromium, message: reason)
      case .notReady: .tabNotReady
      case .viewClosed: .tabClosed
      case .navigationBlocked(let url, let why): .navigationBlocked(url: url, reason: why)
      case .popupBlocked(let url, let why): .popupBlocked(url: url, reason: why)
      case .promptFinished(let message): .notAllowed(message)
      case .navigationFailed(let url, let code, let message): .navigationFailed(url: url, code: code, message: message)
      case .navigationCancelled(let url): .navigationCancelled(url: url)
      case .rendererTerminated(let message): .contentProcessTerminated(reason: message)
      case .scriptFailed(let message): .scriptFailed(message: message)
      case .unsupportedScriptResult(let type): .unsupportedScriptResult(type)
      case .devToolsFailed(let method, let message): .devToolsFailed(method: method, message: message)
      case .snapshotFailed(let message): .snapshotFailed(message)
      case .downloadBlocked(let url): .downloadsUnsupported(url: url)
      case .featureBlocked(let feature, let detail): .featureUnsupported(feature: "\(feature) (\(detail))", engine: .chromium)
      }
    }
  }
  extension ChromiumBrowserTab: WebViewUIDelegate {
    func webView(_ webView: WebView, didRequest prompt: WebPrompt) {
      if case .contextMenu(let menu) = prompt {
        DispatchQueue.main.async { [weak self] in self?.presentContextMenu(menu) }
        return
      }
      guard let mapped = map(prompt) else { return }
      prompts[prompt.id] = mapped
      state.enqueue(mapped)
      guard let delegate else {
        mapped.cancelOrDeny()
        state.report(.featureUnsupported(feature: "\(mapped.kindName) (no tab delegate)", engine: .chromium))
        return
      }
      delegate.tab(self, didRequest: mapped)
    }
    func webView(_ webView: WebView, didCancel prompt: WebPrompt, reason: String) {
      guard let mapped = prompts.removeValue(forKey: prompt.id) else { return }
      mapped.base.withdraw(reason: reason)
      state.remove(mapped.base)
      delegate?.tab(self, didCancel: mapped)
    }
    func webView(_ webView: WebView, didOpen popup: WebPopup) {
      let tab = ChromiumBrowserTab(profile: profile, webView: popup.webView, engine: engine)
      (tab.popupPolicy, tab.urlPolicy) = (popupPolicy, urlPolicy)
      guard let delegate else {
        tab.close()
        state.report(.popupBlocked(url: popup.targetURL, reason: "No tab delegate shows popups."))
        return
      }
      delegate.tab(self, didOpen: BrowserPopup(tab: tab, opener: self, targetURL: popup.targetURL, disposition: Self.disposition(popup.disposition), requestedSize: popup.requestedSize))
    }
    func webView(_ webView: WebView, didBlock popup: WebBlockedPopup) {
      let blocked = BrowserBlockedPopup(url: popup.url, reason: popup.reason)
      state.lastBlockedPopup = blocked
      delegate?.tab(self, didBlock: blocked)
    }
    func webView(_ webView: WebView, wantsToOpenExternally request: WebExternalURLRequest) { BrowserExternalApplication.request(request.url, origin: request.origin, from: self, delegate: delegate) }
    private func finished(_ id: UInt64) { if let mapped = prompts.removeValue(forKey: id) { state.remove(mapped.base) } }
    private func map(_ prompt: WebPrompt) -> BrowserPrompt? {
      let done: () -> Void = { [weak self, id = prompt.id] in self?.finished(id) }
      return switch prompt {
      case .dialog(let request): .dialog(dialogPrompt(request, done: done))
      case .permission(let request): .permission(permissionPrompt(request, done: done))
      case .fileChooser(let request): .fileChooser(fileChooser(request, done: done))
      case .download(let request): .download(download(request, done: done))
      case .authentication(let request): .authentication(authPrompt(request, done: done))
      case .certificateError(let request): .certificateError(certPrompt(request, done: done))
      case .color(let request): .color(colorPrompt(request, done: done))
      case .contextMenu: nil
      }
    }
    private func dialogPrompt(_ request: WebDialogRequest, done: @escaping () -> Void) -> BrowserDialogPrompt {
      BrowserDialogPrompt(kind: Self.dialogKind(request.kind), origin: request.origin, message: request.message, defaultText: request.defaultText) {
        if $0 { request.accept(text: $1) } else { request.cancel() }
        done()
      }
    }
    private func permissionPrompt(_ request: WebPermissionRequest, done: @escaping () -> Void) -> BrowserPermissionPrompt {
      BrowserPermissionPrompt(origin: BrowserPermissionStore.origin(of: request.origin), permissions: BrowserPermissions(rawValue: request.permissions.rawValue)) { answer in
        switch answer {
        case .allow: request.allow()
        case .deny: request.deny()
        case .dismiss: request.dismiss()
        }
        done()
      }
    }
    private func authPrompt(_ request: WebAuthRequest, done: @escaping () -> Void) -> BrowserAuthPrompt {
      BrowserAuthPrompt(space: BrowserProtectionSpace(host: request.host, port: request.port, realm: request.realm, scheme: request.scheme, isProxy: request.isProxy, isSecure: request.origin?.scheme == "https")) {
        if let credential = $0 { request.respond(username: credential.username, password: credential.password) } else { request.cancel() }
        done()
      }
    }
    private func certPrompt(_ request: WebCertificateErrorRequest, done: @escaping () -> Void) -> BrowserCertificatePrompt {
      BrowserCertificatePrompt(url: request.url, message: request.message, errorCode: request.errorCode, subject: request.subject, issuer: request.issuer, isOverridable: request.isOverridable) {
        if $0 { request.proceed() } else { request.cancel() }
        done()
      }
    }
    private func colorPrompt(_ request: WebColorRequest, done: @escaping () -> Void) -> BrowserColorPrompt {
      BrowserColorPrompt(initialColor: request.initialColor) {
        if let hex = $0 { request.choose(hex) } else { request.cancel() }
        done()
      }
    }
    private func fileChooser(_ request: WebFileChooserRequest, done: @escaping () -> Void) -> BrowserFileChooserPrompt {
      let mode: BrowserFileChooserMode = request.mode == .open ? .open : request.mode == .openMultiple ? .openMultiple : request.mode == .openFolder ? .openFolder : .save
      return BrowserFileChooserPrompt(mode: mode, allowedExtensions: request.acceptTypes.flatMap(\.extensions), allowedMIMETypes: request.acceptTypes.map(\.filter).filter { $0.contains("/") }, suggestedName: request.defaultPath.isEmpty ? "" : URL(fileURLWithPath: request.defaultPath).lastPathComponent) { urls in
        if urls.isEmpty { request.cancel() } else { request.choose(urls) }
        done()
      }
    }
    private func download(_ request: WebDownloadRequest, done: @escaping () -> Void) -> BrowserDownloadPrompt {
      BrowserDownloadPrompt(url: request.url, suggestedName: request.suggestedName, mimeType: request.mimeType, totalBytes: request.totalBytes) { [weak self] destination in
        defer { done() }
        guard let destination else {
          request.cancel()
          return
        }
        guard let webDownload = request.save(to: destination), let self else { return }
        let download = BrowserDownload(url: request.url, suggestedName: request.suggestedName, destination: destination, engine: .chromium, totalBytes: request.totalBytes) { () throws(BrowserError) in try Self.mappingErrors { try webDownload.cancel() } }
        engine?.track(download, as: webDownload)
        delegate?.tab(self, didStart: download)
      }
    }
    private func presentContextMenu(_ menu: WebContextMenu) {
      guard !menu.isFinished else { return }
      guard platformView.window != nil else {
        menu.dismiss()
        return
      }
      let context = BrowserContextMenuContext(linkURL: URL(string: menu.context.linkURL), selectionText: menu.context.selectionText, isEditable: menu.context.isEditable)
      let items = linkItems(context) + (delegate?.tab(self, contextMenuItemsFor: context) ?? [])
      WebContextMenuPresenter.present(menu, in: platformView, appItems: items.map { WebAppMenuItem(title: $0.title, action: $0.action) })
    }
    func linkItems(_ context: BrowserContextMenuContext) -> [BrowserContextMenuItem] {
      guard let link = context.linkURL, !link.absoluteString.isEmpty else { return [] }
      return [
        BrowserContextMenuItem(title: "Open Link in New Tab") { [weak self] in self?.openInNewTab(link) },
        BrowserContextMenuItem(title: "Copy Link") {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(link.absoluteString, forType: .string)
        }]
    }
    func openInNewTab(_ url: URL) {
      guard let engine else { return }
      let tab = engine.makeTab(profile: profile, initialURL: url)
      (tab.popupPolicy, tab.urlPolicy) = (popupPolicy, urlPolicy)
      delegate?.tab(self, didOpen: BrowserPopup(tab: tab, opener: self, targetURL: url, disposition: .backgroundTab, requestedSize: nil))
    }
    private static func dialogKind(_ kind: WebDialogKind) -> BrowserDialogKind { kind == .alert ? .alert : kind == .confirm ? .confirm : kind == .prompt ? .prompt : .beforeUnload }
    private static func disposition(_ disposition: WebPopupDisposition) -> BrowserPopupDisposition { disposition == .backgroundTab ? .backgroundTab : disposition == .popup ? .popup : disposition == .window ? .window : .foregroundTab }
  }
  private struct TargetInfoReply: Decodable {
    let targetInfo: Info
    struct Info: Decodable { let targetId: String }
  }
  final class ChromiumAgentInput: BrowserAgentInput {
    weak var webView: WebView?
    init(webView: WebView) { self.webView = webView }
    var isRendererDirect: Bool { true }
    var needsHostWindow: Bool { false }
    func holdForAgent(_ held: Bool) { webView?.rendersOffscreen = held }
    func devToolsTargetID() async throws(BrowserError) -> String? {
      guard let webView else { throw .tabClosed }
      let json = try await ChromiumBrowserTab.mappingAsyncErrors { try await webView.callDevToolsMethod("Target.getTargetInfo") }
      do { return try JSONDecoder().decode(TargetInfoReply.self, from: Data(json.utf8)).targetInfo.targetId }
      catch { throw .devToolsFailed(method: "Target.getTargetInfo", message: "Chromium's reply has no target id.") }
    }
    func prepareForAgent(viewport: CGSize) {
      guard let webView else { return }
      webView.rendersOffscreen = true
      webView.updateGeometry(size: viewport, scale: 2, screenOrigin: .zero)
    }
    func renderer() throws(BrowserError) -> WebContentRenderer {
      guard let webView else { throw .tabClosed }
      return webView.renderer
    }
    private func withRenderer(_ body: (WebContentRenderer) throws -> Void) throws(BrowserError) {
      let target = try renderer()
      try ChromiumBrowserTab.mappingErrors { try body(target) }
    }
    func click(at point: CGPoint, clickCount: Int) throws(BrowserError) { try withRenderer { try $0.agentClick(at: point, clickCount: clickCount) } }
    func click(at point: CGPoint, button: BrowserAgentButton, count: Int) throws(BrowserError) {
      let native: AgentMouseButton = button == .left ? .left : button == .right ? .right : .middle
      try withRenderer { renderer in for index in 1...count { try renderer.agentClick(at: point, button: native, clickCount: index) } }
    }
    func hover(at point: CGPoint) throws(BrowserError) { try withRenderer { try $0.agentMove(to: point) } }
    func drag(from start: CGPoint, to end: CGPoint, remeasure: () async throws -> CGPoint) async throws(BrowserError) -> Bool {
      guard let webView else { throw .tabClosed }
      return try await ChromiumBrowserTab.mappingAsyncErrors { try await webView.agentDrag(from: start, to: end, remeasure: remeasure) }
    }
    func scroll(at point: CGPoint, deltaX: Double, deltaY: Double) throws(BrowserError) { try withRenderer { try $0.agentScroll(at: point, deltaX: -deltaX, deltaY: -deltaY) } }
    func insertText(_ text: String) throws(BrowserError) { try withRenderer { try $0.agentInsertText(text) } }
    func press(_ key: BrowserAgentKey, modifiers: BrowserAgentModifiers) throws(BrowserError) {
      let mapped: [(BrowserAgentModifiers, AgentModifiers)] = [(.shift, .shift), (.control, .control), (.option, .option), (.command, .command)]
      let agentModifiers = mapped.reduce(into: AgentModifiers()) { if modifiers.contains($1.0) { $0.insert($1.1) } }
      try withRenderer { try $0.agentPress(Self.agentKey(key), modifiers: agentModifiers) }
    }
    private static let keyMap: [BrowserAgentKey: AgentKey] = [
      .enter: .enter, .tab: .tab, .escape: .escape, .backspace: .backspace, .delete: .delete,
      .arrowLeft: .arrowLeft, .arrowRight: .arrowRight, .arrowUp: .arrowUp, .arrowDown: .arrowDown, .home: .home, .end: .end, .pageUp: .pageUp, .pageDown: .pageDown]
    private static func agentKey(_ key: BrowserAgentKey) -> AgentKey { if case .character(let character) = key { .character(character) } else { keyMap[key] ?? .enter } }
  }
#endif
