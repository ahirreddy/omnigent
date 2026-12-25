#if os(macOS)
  internal import AppKit
  internal import Foundation
  internal import OmnigentBrowser
  internal import OmnigentWebLayer
  internal import PDFKit

  final class ChromiumBrowserTab: BrowserTab {
    let engineKind = BrowserEngineKind.chromium
    let profile: BrowserProfile
    let state = BrowserTabState()
    let webView: WebView
    let platformView: BrowserPlatformView
    let keyboardView: BrowserPlatformView
    weak var delegate: (any BrowserTabDelegate)?
    private(set) weak var engine: ChromiumBrowserEngine?
    var prompts: [UInt64: BrowserPrompt] = [:]
    private var syncedWebViewError: WebLayerError?
    private(set) lazy var agentInput: any BrowserAgentInput = ChromiumAgentInput(webView: webView)
    var popupPolicy = BrowserPopupPolicy.requireUserGesture {
      didSet { webView.popupPolicy = Self.webPolicy(popupPolicy) }
    }
    var urlPolicy: (any BrowserURLPolicy)? {
      didSet { webView.navigationRules = urlPolicy.map { Self.webRules($0.rules) } }
    }
    init(profile: BrowserProfile, webView: WebView, engine: ChromiumBrowserEngine?) {
      self.profile = profile
      self.webView = webView
      self.engine = engine
      let layerView = WebLayerView(webView: webView)
      platformView = layerView
      keyboardView = layerView.keyboardView
      webView.uiDelegate = self
      webView.onStateChange = { [weak self] in self?.syncState() }
      syncState()
    }
    func load(_ url: URL) {
      if let urlPolicy, case .deny(let reason) = urlPolicy.evaluate(url) {
        state.report(.navigationBlocked(url: url, reason: reason))
        return
      }
      webView.load(url)
    }
    func goBack() { webView.goBack() }
    func goForward() { webView.goForward() }
    func reload() { webView.reload() }
    func stopLoading() { webView.stopLoading() }
    private static func mapError(_ error: any Error) -> BrowserError {
      if let webError = error as? WebLayerError { return convert(webError) }
      if let browserError = error as? BrowserError { return browserError }
      return .notAllowed(error.localizedDescription)
    }
    static func mappingErrors<Value>(_ body: () throws -> Value) throws(BrowserError) -> Value {
      do { return try body() } catch { throw mapError(error) }
    }
    static func mappingAsyncErrors<Value>(_ body: () async throws -> Value)
      async throws(BrowserError) -> Value
    {
      do { return try await body() } catch { throw mapError(error) }
    }
    func evaluateJavaScript(_ script: String) async throws(BrowserError) -> BrowserScriptValue {
      Self.convert(
        try await Self.mappingAsyncErrors { try await webView.evaluateJavaScript(script) })
    }
    func takeSnapshotPNG() async throws(BrowserError) -> Data {
      try await Self.mappingAsyncErrors { try await webView.snapshotPNG() }
    }
    func find(_ text: String, forward: Bool, caseSensitive: Bool) async throws(BrowserError)
      -> BrowserFindResult
    {
      let result = try await Self.mappingAsyncErrors {
        try await webView.find(text, forward: forward, caseSensitive: caseSensitive)
      }
      return BrowserFindResult(
        matchFound: result.matchFound, matchCount: result.matchCount,
        activeMatch: result.activeMatch)
    }
    func showDevTools() throws(BrowserError) {
      try Self.mappingErrors { try webView.showDevTools() }
    }
    func close() {
      webView.close()
      syncState()
    }
    func syncState() {
      (state.url, state.title, state.isLoading, state.estimatedProgress) = (
        webView.url, webView.title, webView.isLoading, webView.estimatedProgress
      )
      (state.canGoBack, state.canGoForward, state.isClosed, state.faviconURL) = (
        webView.canGoBack, webView.canGoForward, webView.status == .closed,
        webView.faviconURLs.first
      )
      (state.isAudible, state.isMuted, state.zoomFactor) = (
        webView.isAudible, webView.isAudioMuted, pow(1.2, webView.zoomLevel)
      )
      // Clearing an engine error must preserve a newer notice from the tab.
      if webView.lastError != syncedWebViewError {
        if let next = webView.lastError {
          state.lastError = Self.convert(next)
        } else if state.lastError == syncedWebViewError.map(Self.convert) {
          state.lastError = nil
        }
        syncedWebViewError = webView.lastError
      }
    }
    static func webPolicy(_ policy: BrowserPopupPolicy) -> WebPopupPolicy {
      switch policy {
      case .allow: .allow
      case .requireUserGesture: .requireUserGesture
      case .block: .block
      }
    }
    static func webRules(_ rules: BrowserURLRules) -> WebNavigationRules {
      WebNavigationRules(
        schemes: rules.schemes, allow: rules.allow, deny: rules.deny,
        blockPrivateAddresses: rules.blockPrivateAddresses, allowLoopback: rules.allowLoopback)
    }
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
      switch error {
      case .hostNotBundled: return .engineNotBundled(.chromium, reason: reason)
      case .launchFailed, .channelFailed, .handshakeFailed, .protocolMismatch,
        .hostInitializationFailed, .hostTimedOut, .renderingUnavailable:
        return .engineFailedToStart(.chromium, reason: reason)
      case .hostExited, .hostUnresponsive: return .engineStopped(.chromium, reason: reason)
      case .hostError, .invalidArgument: return .engineError(.chromium, message: reason)
      case .notReady: return .tabNotReady
      case .viewClosed: return .tabClosed
      case .navigationBlocked(let url, let why): return .navigationBlocked(url: url, reason: why)
      case .popupBlocked(let url, let why): return .popupBlocked(url: url, reason: why)
      case .promptFinished(let message): return .notAllowed(message)
      case .navigationFailed(let url, let code, let message):
        return .navigationFailed(url: url, code: code, message: message)
      case .navigationCancelled(let url): return .navigationCancelled(url: url)
      case .rendererTerminated(let message): return .contentProcessTerminated(reason: message)
      case .scriptFailed(let message): return .scriptFailed(message: message)
      case .unsupportedScriptResult(let type): return .unsupportedScriptResult(type)
      case .devToolsFailed(let method, let message):
        return .devToolsFailed(method: method, message: message)
      case .snapshotFailed(let message): return .snapshotFailed(message)
      case .downloadBlocked(let url): return .downloadsUnsupported(url: url)
      case .featureBlocked(let feature, let detail):
        return .featureUnsupported(feature: "\(feature) (\(detail))", engine: .chromium)
      }
    }
  }

  extension ChromiumBrowserTab {
    func reload(ignoringCache: Bool) { webView.reload(ignoringCache: ignoringCache) }
    func stopFinding() { webView.stopFinding() }
    func setZoomFactor(_ factor: Double) {
      // Chromium zoom levels are logarithmic: each step of 1 is 20%.
      webView.setZoomLevel(log(max(0.01, factor)) / log(1.2))
      syncState()
    }
    func setAudioMuted(_ muted: Bool) {
      webView.setAudioMuted(muted)
      syncState()
    }
    var navigationHistory: BrowserNavigationHistory {
      if let history = webView.navigationHistory, !history.entries.isEmpty {
        return BrowserNavigationHistory(
          entries: history.entries.map { BrowserNavigationEntry(url: $0.url, title: $0.title) },
          currentIndex: history.currentIndex)
      }
      guard let url = webView.url else { return .empty }
      return BrowserNavigationHistory(
        entries: [BrowserNavigationEntry(url: url, title: webView.title)], currentIndex: 0)
    }
    var engineRestoreData: Data? { nil }
    func restoreEngineState(_ data: Data) -> Bool { false }
    func printPage() async throws(BrowserError) {
      guard let window = platformView.window else {
        throw .printFailed("The page is not in a window.")
      }
      let json = try await Self.mappingAsyncErrors {
        try await webView.callDevToolsMethod(
          "Page.printToPDF", paramsJSON: #"{"printBackground":true}"#)
      }
      struct Result: Decodable { let data: String }
      let pdf: Data
      do {
        let result = try JSONDecoder().decode(Result.self, from: Data(json.utf8))
        guard let decoded = Data(base64Encoded: result.data) else {
          throw BrowserError.printFailed("Chromium returned PDF data that is not base64.")
        }
        pdf = decoded
      } catch let error as BrowserError {
        throw error
      } catch {
        throw .printFailed("Chromium's PDF reply is malformed: \(error.localizedDescription)")
      }
      guard let document = PDFDocument(data: pdf),
        let operation = document.printOperation(
          for: NSPrintInfo.shared, scalingMode: .pageScaleNone, autoRotate: true)
      else { throw .printFailed("The page's PDF could not be prepared for printing.") }
      // coverage:off the print sheet; the flow testPrintShowsThePrintSheet prints with Chromium
      operation.jobTitle = webView.title
      operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }
    // coverage:on
    func viewSourceURL() throws(BrowserError) -> URL {
      guard let url = webView.url, let source = URL(string: "view-source:\(url.absoluteString)")
      else { throw .invalidURL("view-source") }
      return source
    }
    static let isolatedWorldName = "omnigent-design-tools"
    var evaluatesInIsolatedWorld: Bool { true }
    func evaluateIsolatedJavaScript(_ script: String) async throws(BrowserError)
      -> BrowserScriptValue
    {
      Self.convert(
        try await Self.mappingAsyncErrors {
          try await webView.evaluateIsolatedJavaScript(script, worldName: Self.isolatedWorldName)
        })
    }
  }

  extension ChromiumBrowserTab: WebViewUIDelegate {
    func webView(_ webView: WebView, didRequest prompt: WebPrompt) {
      if case .contextMenu(let menu) = prompt {
        // Present after this message is handled; the menu runs a tracking loop.
        DispatchQueue.main.async { [weak self] in self?.presentContextMenu(menu) }
        return
      }
      guard let mapped = map(prompt) else { return }
      prompts[prompt.id] = mapped
      state.enqueue(mapped)
      guard let delegate else {
        mapped.cancelOrDeny()
        state.report(
          .featureUnsupported(feature: "\(mapped.kindName) (no tab delegate)", engine: .chromium))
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
      tab.popupPolicy = popupPolicy
      tab.urlPolicy = urlPolicy
      let browserPopup = BrowserPopup(
        tab: tab, opener: self, targetURL: popup.targetURL,
        disposition: Self.disposition(popup.disposition), requestedSize: popup.requestedSize)
      guard let delegate else {
        tab.close()
        state.report(.popupBlocked(url: popup.targetURL, reason: "No tab delegate shows popups."))
        return
      }
      delegate.tab(self, didOpen: browserPopup)
    }
    func webView(_ webView: WebView, didBlock popup: WebBlockedPopup) {
      let blocked = BrowserBlockedPopup(url: popup.url, reason: popup.reason)
      state.lastBlockedPopup = blocked
      delegate?.tab(self, didBlock: blocked)
    }
    func webView(_ webView: WebView, wantsToOpenExternally request: WebExternalURLRequest) {
      BrowserExternalApplication.request(
        request.url, origin: request.origin, from: self, delegate: delegate)
    }
    private func finished(_ id: UInt64) {
      if let mapped = prompts.removeValue(forKey: id) { state.remove(mapped.base) }
    }
    private func map(_ prompt: WebPrompt) -> BrowserPrompt? {
      let id = prompt.id
      let done: () -> Void = { [weak self] in self?.finished(id) }
      switch prompt {
      case .dialog(let request):
        return .dialog(
          BrowserDialogPrompt(
            kind: Self.dialogKind(request.kind), origin: request.origin, message: request.message,
            defaultText: request.defaultText
          ) { accepted, text in
            if accepted { request.accept(text: text) } else { request.cancel() }
            done()
          })
      case .permission(let request):
        return .permission(
          BrowserPermissionPrompt(
            origin: BrowserPermissionStore.origin(of: request.origin),
            permissions: BrowserPermissions(rawValue: request.permissions.rawValue)
          ) { answer in
            switch answer {
            case .allow: request.allow()
            case .deny: request.deny()
            case .dismiss: request.dismiss()
            }
            done()
          })
      case .fileChooser(let request): return .fileChooser(fileChooser(request, done: done))
      case .download(let request): return .download(download(request, done: done))
      case .authentication(let request):
        let space = BrowserProtectionSpace(
          host: request.host, port: request.port, realm: request.realm, scheme: request.scheme,
          isProxy: request.isProxy, isSecure: request.origin?.scheme == "https")
        return .authentication(
          BrowserAuthPrompt(space: space) { credential in
            if let credential {
              request.respond(username: credential.username, password: credential.password)
            } else {
              request.cancel()
            }
            done()
          })
      case .certificateError(let request):
        return .certificateError(
          BrowserCertificatePrompt(
            url: request.url, message: request.message, errorCode: request.errorCode,
            subject: request.subject, issuer: request.issuer, isOverridable: request.isOverridable
          ) { proceed in
            if proceed { request.proceed() } else { request.cancel() }
            done()
          })
      case .color(let request):
        return .color(
          BrowserColorPrompt(initialColor: request.initialColor) { hex in
            if let hex { request.choose(hex) } else { request.cancel() }
            done()
          })
      case .contextMenu: return nil
      }
    }
    private func fileChooser(_ request: WebFileChooserRequest, done: @escaping () -> Void)
      -> BrowserFileChooserPrompt
    {
      let mode: BrowserFileChooserMode =
        switch request.mode {
        case .open: .open
        case .openMultiple: .openMultiple
        case .openFolder: .openFolder
        case .save: .save
        }
      return BrowserFileChooserPrompt(
        mode: mode, allowedExtensions: request.acceptTypes.flatMap(\.extensions),
        allowedMIMETypes: request.acceptTypes.map(\.filter).filter { $0.contains("/") },
        suggestedName: request.defaultPath.isEmpty
          ? "" : URL(fileURLWithPath: request.defaultPath).lastPathComponent
      ) { urls in
        if urls.isEmpty { request.cancel() } else { request.choose(urls) }
        done()
      }
    }
    private func download(_ request: WebDownloadRequest, done: @escaping () -> Void)
      -> BrowserDownloadPrompt
    {
      BrowserDownloadPrompt(
        url: request.url, suggestedName: request.suggestedName, mimeType: request.mimeType,
        totalBytes: request.totalBytes
      ) { [weak self] destination in
        defer { done() }
        guard let destination else {
          request.cancel()
          return
        }
        guard let webDownload = request.save(to: destination), let self else { return }
        let download = BrowserDownload(
          url: request.url, suggestedName: request.suggestedName, destination: destination,
          engine: .chromium, totalBytes: request.totalBytes
        ) { () throws(BrowserError) in try Self.mappingErrors { try webDownload.cancel() } }
        engine?.track(download, as: webDownload)
        delegate?.tab(self, didStart: download)
      }
    }
    private func presentContextMenu(_ menu: WebContextMenu) {
      guard !menu.isFinished else { return }
      guard platformView.window != nil else {
        menu.dismiss()  // Off-screen (agent) tabs never show menus.
        return
      }
      let context = BrowserContextMenuContext(
        linkURL: URL(string: menu.context.linkURL), selectionText: menu.context.selectionText,
        isEditable: menu.context.isEditable)
      let items = linkItems(context) + (delegate?.tab(self, contextMenuItemsFor: context) ?? [])
      WebContextMenuPresenter.present(
        menu, in: platformView,
        appItems: items.map { WebAppMenuItem(title: $0.title, action: $0.action) })
    }
    func linkItems(_ context: BrowserContextMenuContext) -> [BrowserContextMenuItem] {
      guard let link = context.linkURL, !link.absoluteString.isEmpty else { return [] }
      return [
        BrowserContextMenuItem(title: "Open Link in New Tab") { [weak self] in
          self?.openInNewTab(link)
        },
        BrowserContextMenuItem(title: "Copy Link") {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(link.absoluteString, forType: .string)
        },
      ]
    }
    func openInNewTab(_ url: URL) {
      guard let engine else { return }
      let tab = engine.makeTab(profile: profile, initialURL: url)
      tab.popupPolicy = popupPolicy
      tab.urlPolicy = urlPolicy
      delegate?.tab(
        self,
        didOpen: BrowserPopup(
          tab: tab, opener: self, targetURL: url, disposition: .backgroundTab, requestedSize: nil))
    }
    private static func dialogKind(_ kind: WebDialogKind) -> BrowserDialogKind {
      switch kind {
      case .alert: .alert
      case .confirm: .confirm
      case .prompt: .prompt
      case .beforeUnload: .beforeUnload
      }
    }
    private static func disposition(_ disposition: WebPopupDisposition) -> BrowserPopupDisposition {
      switch disposition {
      case .currentTab, .foregroundTab: .foregroundTab
      case .backgroundTab: .backgroundTab
      case .popup: .popup
      case .window: .window
      }
    }
  }

  private struct TargetInfoReply: Decodable {
    let targetInfo: TargetInfo
  }

  private struct TargetInfo: Decodable {
    let targetId: String
  }

  final class ChromiumAgentInput: BrowserAgentInput {
    weak var webView: WebView?
    init(webView: WebView) { self.webView = webView }
    var isRendererDirect: Bool { true }
    var needsHostWindow: Bool { false }
    func holdForAgent(_ held: Bool) { webView?.rendersOffscreen = held }
    func devToolsTargetID() async throws(BrowserError) -> String? {
      guard let webView else { throw .tabClosed }
      let json = try await ChromiumBrowserTab.mappingAsyncErrors {
        try await webView.callDevToolsMethod("Target.getTargetInfo")
      }
      do {
        return try JSONDecoder().decode(TargetInfoReply.self, from: Data(json.utf8)).targetInfo
          .targetId
      } catch {
        throw .devToolsFailed(
          method: "Target.getTargetInfo", message: "Chromium's reply has no target id.")
      }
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
    func click(at point: CGPoint, clickCount: Int) throws(BrowserError) {
      try withRenderer { try $0.agentClick(at: point, clickCount: clickCount) }
    }
    func scroll(at point: CGPoint, deltaX: Double, deltaY: Double) throws(BrowserError) {
      // Chromium wheel deltas are positive for scrolling up and left.
      try withRenderer { try $0.agentScroll(at: point, deltaX: -deltaX, deltaY: -deltaY) }
    }
    func insertText(_ text: String) throws(BrowserError) {
      try withRenderer { try $0.agentInsertText(text) }
    }
    func press(_ key: BrowserAgentKey, modifiers: BrowserAgentModifiers) throws(BrowserError) {
      var agentModifiers: AgentModifiers = []
      if modifiers.contains(.shift) { agentModifiers.insert(.shift) }
      if modifiers.contains(.control) { agentModifiers.insert(.control) }
      if modifiers.contains(.option) { agentModifiers.insert(.option) }
      if modifiers.contains(.command) { agentModifiers.insert(.command) }
      try withRenderer { try $0.agentPress(Self.agentKey(key), modifiers: agentModifiers) }
    }
    // swiftlint:disable:next cyclomatic_complexity
    private static func agentKey(_ key: BrowserAgentKey) -> AgentKey {
      switch key {
      case .character(let character): .character(character)
      case .enter: .enter
      case .tab: .tab
      case .escape: .escape
      case .backspace: .backspace
      case .delete: .delete
      case .arrowLeft: .arrowLeft
      case .arrowRight: .arrowRight
      case .arrowUp: .arrowUp
      case .arrowDown: .arrowDown
      case .home: .home
      case .end: .end
      case .pageUp: .pageUp
      case .pageDown: .pageDown
      }
    }
  }

  extension ChromiumAgentInput {
    func click(at point: CGPoint, button: BrowserAgentButton, count: Int) throws(BrowserError) {
      let native: AgentMouseButton =
        switch button {
        case .left: .left
        case .right: .right
        case .middle: .middle
        }
      try withRenderer { renderer in
        for index in 1...count {
          try renderer.agentClick(at: point, button: native, clickCount: index)
        }
      }
    }
    func hover(at point: CGPoint) throws(BrowserError) {
      try withRenderer { try $0.agentMove(to: point) }
    }
    func drag(from start: CGPoint, to end: CGPoint, remeasure: () async throws -> CGPoint)
      async throws(BrowserError) -> Bool
    {
      guard let webView else { throw .tabClosed }
      return try await ChromiumBrowserTab.mappingAsyncErrors {
        try await webView.agentDrag(from: start, to: end, remeasure: remeasure)
      }
    }
  }
#endif
