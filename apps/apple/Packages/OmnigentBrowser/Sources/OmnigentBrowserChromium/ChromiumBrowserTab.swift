#if os(macOS)
  internal import AppKit
  internal import Foundation
  internal import OmnigentBrowser
  internal import OmnigentWebLayer
  internal import PDFKit

  /// A `BrowserTab` over one `WebView`. Prompts, popups and downloads from the web layer are
  /// mapped to the engine-neutral types in `ChromiumBrowserTab+Prompts.swift`.
  final class ChromiumBrowserTab: BrowserTab {
    let engineKind = BrowserEngineKind.chromium
    let profile: BrowserProfile
    let state = BrowserTabState()
    let webView: WebView
    let platformView: BrowserPlatformView
    let keyboardView: BrowserPlatformView
    weak var delegate: (any BrowserTabDelegate)?
    private(set) weak var engine: ChromiumBrowserEngine?
    /// Web-layer prompt ID to the engine-neutral prompt handed to the delegate.
    var prompts: [UInt64: BrowserPrompt] = [:]
    /// The web view's error that `state.lastError` last took.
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

    func evaluateJavaScript(_ script: String) async throws(BrowserError) -> BrowserScriptValue {
      do {
        return Self.convert(try await webView.evaluateJavaScript(script))
      } catch {
        throw Self.convert(error)
      }
    }

    func takeSnapshotPNG() async throws(BrowserError) -> Data {
      do {
        return try await webView.snapshotPNG()
      } catch {
        throw Self.convert(error)
      }
    }

    func find(_ text: String, forward: Bool, caseSensitive: Bool) async throws(BrowserError)
      -> BrowserFindResult
    {
      do {
        let result = try await webView.find(text, forward: forward, caseSensitive: caseSensitive)
        return BrowserFindResult(
          matchFound: result.matchFound, matchCount: result.matchCount,
          activeMatch: result.activeMatch)
      } catch {
        throw Self.convert(error)
      }
    }

    func showDevTools() throws(BrowserError) {
      do {
        try webView.showDevTools()
      } catch {
        throw Self.convert(error)
      }
    }

    func close() {
      webView.close()
      syncState()
    }

    func syncState() {
      state.url = webView.url
      state.title = webView.title
      state.isLoading = webView.isLoading
      state.estimatedProgress = webView.estimatedProgress
      state.canGoBack = webView.canGoBack
      state.canGoForward = webView.canGoForward
      // Clearing an engine error must preserve a newer notice from the tab.
      if webView.lastError != syncedWebViewError {
        if let next = webView.lastError {
          state.lastError = Self.convert(next)
        } else if state.lastError == syncedWebViewError.map(Self.convert) {
          state.lastError = nil
        }
        syncedWebViewError = webView.lastError
      }
      state.isClosed = webView.status == .closed
      state.faviconURL = webView.faviconURLs.first
      state.isAudible = webView.isAudible
      state.isMuted = webView.isAudioMuted
      state.zoomFactor = pow(1.2, webView.zoomLevel)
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

    static func convert(_ error: WebLayerError) -> BrowserError {
      engineError(error) ?? policyError(error) ?? pageError(error)
    }

    /// Blocks by the tab's policies and answers to finished prompts; nil for anything else.
    private static func policyError(_ error: WebLayerError) -> BrowserError? {
      switch error {
      case .navigationBlocked(let url, let reason): .navigationBlocked(url: url, reason: reason)
      case .popupBlocked(let url, let reason): .popupBlocked(url: url, reason: reason)
      case .promptFinished(let message): .notAllowed(message)
      default: nil
      }
    }

    /// Host and engine lifecycle failures; nil for page-level errors.
    private static func engineError(_ error: WebLayerError) -> BrowserError? {
      let reason = error.localizedDescription
      switch error {
      case .hostNotBundled:
        return .engineNotBundled(.chromium, reason: reason)
      case .launchFailed, .channelFailed, .handshakeFailed, .protocolMismatch,
        .hostInitializationFailed, .hostTimedOut, .renderingUnavailable:
        return .engineFailedToStart(.chromium, reason: reason)
      case .hostExited, .hostUnresponsive:
        return .engineStopped(.chromium, reason: reason)
      case .hostError, .invalidArgument:
        return .engineError(.chromium, message: reason)
      case .notReady:
        return .tabNotReady
      case .viewClosed:
        return .tabClosed
      default:
        return nil
      }
    }

    private static func pageError(_ error: WebLayerError) -> BrowserError {
      switch error {
      case .navigationFailed(let url, let code, let message):
        .navigationFailed(url: url, code: code, message: message)
      case .navigationCancelled(let url):
        .navigationCancelled(url: url)
      case .rendererTerminated(let message):
        .contentProcessTerminated(reason: message)
      case .scriptFailed(let message):
        .scriptFailed(message: message)
      case .unsupportedScriptResult(let type):
        .unsupportedScriptResult(type)
      case .devToolsFailed(let method, let message):
        .devToolsFailed(method: method, message: message)
      case .snapshotFailed(let message):
        .snapshotFailed(message)
      case .downloadBlocked(let url):
        .downloadsUnsupported(url: url)
      case .featureBlocked(let feature, let detail):
        .featureUnsupported(feature: "\(feature) (\(detail))", engine: .chromium)
      default:
        .engineError(.chromium, message: error.localizedDescription)
      }
    }
  }

  /// Browsing state on Chromium, from protocol 1.2 hosts: favicons, audible state and mute,
  /// history, hard reload. Print goes through a PDF, so no print UI opens in the host.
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
      // Hosts before 1.2 report no list; the current page is all there is.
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
      let json: String
      do {
        json = try await webView.callDevToolsMethod(
          "Page.printToPDF", paramsJSON: #"{"printBackground":true}"#)
      } catch {
        throw Self.convert(error)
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
      else {
        throw .printFailed("The page's PDF could not be prepared for printing.")
      }
      // coverage:off the print sheet; the flow testPrintShowsThePrintSheet prints with Chromium
      operation.jobTitle = webView.title
      operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }
    // coverage:on

    func viewSourceURL() throws(BrowserError) -> URL {
      guard let url = webView.url, let source = URL(string: "view-source:\(url.absoluteString)")
      else {
        throw .invalidURL("view-source")
      }
      return source
    }

    /// The world isolated scripts run in, apart from the page's scripts.
    static let isolatedWorldName = "omnigent-design-tools"

    var evaluatesInIsolatedWorld: Bool { true }

    /// Runs `script` in an isolated world DevTools makes for the page's document.
    func evaluateIsolatedJavaScript(_ script: String) async throws(BrowserError)
      -> BrowserScriptValue
    {
      do {
        return Self.convert(
          try await webView.evaluateIsolatedJavaScript(script, worldName: Self.isolatedWorldName))
      } catch {
        throw Self.convert(error)
      }
    }
  }

  /// Maps web-layer prompts, popups and downloads to the engine-neutral API.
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
        deny(mapped)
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

    /// Finishes a prompt locally once it is answered.
    private func finished(_ id: UInt64) {
      if let mapped = prompts.removeValue(forKey: id) {
        state.remove(mapped.base)
      }
    }

    private func deny(_ prompt: BrowserPrompt) {
      switch prompt {
      case .dialog(let dialog): dialog.cancel()
      case .permission(let permission): permission.deny()
      case .fileChooser(let chooser): chooser.cancel()
      case .download(let download): download.cancel()
      case .authentication(let auth): auth.cancel()
      case .certificateError(let certificate): certificate.cancel()
      case .color(let color): color.cancel()
      }
    }

    private func map(_ prompt: WebPrompt) -> BrowserPrompt? {
      let id = prompt.id
      switch prompt {
      case .dialog(let request): return .dialog(dialog(request, id: id))
      case .permission(let request): return .permission(permission(request, id: id))
      case .fileChooser(let request): return .fileChooser(fileChooser(request, id: id))
      case .download(let request): return .download(download(request, id: id))
      case .authentication(let request): return .authentication(authentication(request, id: id))
      case .certificateError(let request): return .certificateError(certificate(request, id: id))
      case .color(let request): return .color(color(request, id: id))
      case .contextMenu: return nil
      }
    }

    private func dialog(_ request: WebDialogRequest, id: UInt64) -> BrowserDialogPrompt {
      BrowserDialogPrompt(
        kind: Self.dialogKind(request.kind), origin: request.origin, message: request.message,
        defaultText: request.defaultText
      ) { [weak self] accepted, text in
        if accepted {
          request.accept(text: text)
        } else {
          request.cancel()
        }
        self?.finished(id)
      }
    }

    private func permission(_ request: WebPermissionRequest, id: UInt64) -> BrowserPermissionPrompt
    {
      BrowserPermissionPrompt(
        origin: BrowserPermissionStore.origin(of: request.origin),
        permissions: BrowserPermissions(rawValue: request.permissions.rawValue)
      ) { [weak self] answer in
        switch answer {
        case .allow: request.allow()
        case .deny: request.deny()
        case .dismiss: request.dismiss()
        }
        self?.finished(id)
      }
    }

    private func color(_ request: WebColorRequest, id: UInt64) -> BrowserColorPrompt {
      BrowserColorPrompt(initialColor: request.initialColor) { [weak self] hex in
        if let hex {
          request.choose(hex)
        } else {
          request.cancel()
        }
        self?.finished(id)
      }
    }

    private func fileChooser(_ request: WebFileChooserRequest, id: UInt64)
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
      ) { [weak self] urls in
        if urls.isEmpty {
          request.cancel()
        } else {
          request.choose(urls)
        }
        self?.finished(id)
      }
    }

    private func download(_ request: WebDownloadRequest, id: UInt64) -> BrowserDownloadPrompt {
      BrowserDownloadPrompt(
        url: request.url, suggestedName: request.suggestedName, mimeType: request.mimeType,
        totalBytes: request.totalBytes
      ) { [weak self] destination in
        defer { self?.finished(id) }
        guard let destination else {
          request.cancel()
          return
        }
        guard let webDownload = request.save(to: destination), let self else { return }
        let download = BrowserDownload(
          url: request.url, suggestedName: request.suggestedName, destination: destination,
          engine: .chromium, totalBytes: request.totalBytes
        ) { () throws(BrowserError) in
          do throws(WebLayerError) {
            try webDownload.cancel()
          } catch {
            throw Self.convert(error)
          }
        }
        engine?.track(download, as: webDownload)
        delegate?.tab(self, didStart: download)
      }
    }

    private func authentication(_ request: WebAuthRequest, id: UInt64) -> BrowserAuthPrompt {
      let space = BrowserProtectionSpace(
        host: request.host, port: request.port, realm: request.realm, scheme: request.scheme,
        isProxy: request.isProxy, isSecure: request.origin?.scheme == "https")
      return BrowserAuthPrompt(space: space) { [weak self] credential in
        if let credential {
          request.respond(username: credential.username, password: credential.password)
        } else {
          request.cancel()
        }
        self?.finished(id)
      }
    }

    private func certificate(_ request: WebCertificateErrorRequest, id: UInt64)
      -> BrowserCertificatePrompt
    {
      BrowserCertificatePrompt(
        url: request.url, message: request.message, errorCode: request.errorCode,
        subject: request.subject, issuer: request.issuer, isOverridable: request.isOverridable
      ) { [weak self] proceed in
        if proceed {
          request.proceed()
        } else {
          request.cancel()
        }
        self?.finished(id)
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
      var items = linkItems(context)
      items += delegate?.tab(self, contextMenuItemsFor: context) ?? []
      WebContextMenuPresenter.present(
        menu, in: platformView,
        appItems: items.map { item in WebAppMenuItem(title: item.title, action: item.action) })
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

    /// Opens `url` in a new tab of this profile, without an opener. As in Chrome, the tab opens
    /// in the background: this tab stays selected and keeps the keyboard.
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

  /// `Target.getTargetInfo`'s reply, as far as the agent's DevTools proxy needs it.
  private struct TargetInfoReply: Decodable {
    let targetInfo: TargetInfo
  }

  private struct TargetInfo: Decodable {
    let targetId: String
  }

  /// Agent input on Chromium: the web layer's renderer-direct path.
  final class ChromiumAgentInput: BrowserAgentInput {
    weak var webView: WebView?

    init(webView: WebView) {
      self.webView = webView
    }

    var isRendererDirect: Bool { true }
    var needsHostWindow: Bool { false }

    func holdForAgent(_ held: Bool) {
      webView?.rendersOffscreen = held
    }

    func devToolsTargetID() async throws(BrowserError) -> String? {
      guard let webView else { throw .tabClosed }
      let json: String
      do {
        json = try await webView.callDevToolsMethod("Target.getTargetInfo")
      } catch {
        throw ChromiumBrowserTab.convert(error)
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

    func click(at point: CGPoint, clickCount: Int) throws(BrowserError) {
      let renderer = try renderer()
      do {
        try renderer.agentClick(at: point, clickCount: clickCount)
      } catch {
        throw ChromiumBrowserTab.convert(error)
      }
    }

    func scroll(at point: CGPoint, deltaX: Double, deltaY: Double) throws(BrowserError) {
      let renderer = try renderer()
      do {
        // Chromium wheel deltas are positive for scrolling up and left.
        try renderer.agentScroll(at: point, deltaX: -deltaX, deltaY: -deltaY)
      } catch {
        throw ChromiumBrowserTab.convert(error)
      }
    }

    func insertText(_ text: String) throws(BrowserError) {
      let renderer = try renderer()
      do {
        try renderer.agentInsertText(text)
      } catch {
        throw ChromiumBrowserTab.convert(error)
      }
    }

    func press(_ key: BrowserAgentKey, modifiers: BrowserAgentModifiers) throws(BrowserError) {
      var agentModifiers: AgentModifiers = []
      if modifiers.contains(.shift) { agentModifiers.insert(.shift) }
      if modifiers.contains(.control) { agentModifiers.insert(.control) }
      if modifiers.contains(.option) { agentModifiers.insert(.option) }
      if modifiers.contains(.command) { agentModifiers.insert(.command) }
      let renderer = try renderer()
      do {
        try renderer.agentPress(Self.agentKey(key), modifiers: agentModifiers)
      } catch {
        throw ChromiumBrowserTab.convert(error)
      }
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
      let renderer = try renderer()
      do {
        for index in 1...count {
          try renderer.agentClick(at: point, button: native, clickCount: index)
        }
      } catch { throw ChromiumBrowserTab.convert(error) }
    }
    func hover(at point: CGPoint) throws(BrowserError) {
      let renderer = try renderer()
      do { try renderer.agentMove(to: point) } catch { throw ChromiumBrowserTab.convert(error) }
    }
    func drag(from start: CGPoint, to end: CGPoint, remeasure: () async throws -> CGPoint)
      async throws(BrowserError) -> Bool
    {
      guard let webView else { throw .tabClosed }
      do { return try await webView.agentDrag(from: start, to: end, remeasure: remeasure) } catch {
        throw ChromiumBrowserTab.convert(error)
      }
    }

  }
#endif
