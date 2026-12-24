internal import CoreGraphics
internal import Foundation
internal import Security
internal import WebKit

#if os(macOS)
  internal import AppKit
#else
  internal import UIKit
#endif

/// Navigation on WebKit: the URL policy for every navigation, downloads through `WKDownload`,
/// HTTP authentication and certificate errors as engine-neutral prompts.
extension SystemBrowserTab: WKNavigationDelegate {
  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation?) {
    state.lastError = nil
  }

  func webView(_ webView: WKWebView, didCommit navigation: WKNavigation?) {
    mainFrameCommitted()
  }

  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation?,
    withError error: any Error
  ) {
    let failingURL = (error as NSError).userInfo[NSURLErrorFailingURLErrorKey] as? URL
    report(error, url: failingURL ?? webView.url)
  }

  func webView(
    _ webView: WKWebView, didFail navigation: WKNavigation?, withError error: any Error
  ) {
    report(error, url: webView.url)
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    state.lastError = .contentProcessTerminated(reason: "WebKit did not say why.")
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
  ) {
    if let url = navigationAction.request.url, let urlPolicy,
      case .deny(let reason) = urlPolicy.evaluate(url)
    {
      state.lastError = .navigationBlocked(url: url, reason: reason)
      decisionHandler(.cancel)
      return
    }
    if let url = navigationAction.request.url, let scheme = url.scheme,
      !WKWebView.handlesURLScheme(scheme), BrowserExternalApplication.isExternal(url)
    {
      // WebKit would fail with "unsupported URL"; offer the registered app instead.
      decisionHandler(.cancel)
      BrowserExternalApplication.request(
        url, origin: navigationAction.sourceFrame.request.url, from: self, delegate: delegate)
      return
    }
    decisionHandler(navigationAction.shouldPerformDownload ? .download : .allow)
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
    decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void
  ) {
    let response = navigationResponse.response as? HTTPURLResponse
    let attachment =
      response?.value(forHTTPHeaderField: "Content-Disposition")?.lowercased()
      .hasPrefix("attachment") == true
    if navigationResponse.isForMainFrame, attachment || !navigationResponse.canShowMIMEType {
      decisionHandler(.download)
      return
    }
    decisionHandler(.allow)
  }

  func webView(
    _ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload
  ) {
    track(download)
  }

  func webView(
    _ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload
  ) {
    track(download)
  }

  private func track(_ download: WKDownload) {
    let tracker = SystemDownloadTracker(tab: self, download: download)
    downloadTrackers[ObjectIdentifier(download)] = tracker
    download.delegate = tracker
  }

  func webView(
    _ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
    completionHandler:
      @escaping @MainActor @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    let space = challenge.protectionSpace
    switch space.authenticationMethod {
    case NSURLAuthenticationMethodServerTrust:
      serverTrust(challenge, completionHandler: completionHandler)
    case NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest,
      NSURLAuthenticationMethodDefault, NSURLAuthenticationMethodNTLM:
      let prompt = BrowserAuthPrompt(
        space: BrowserProtectionSpace(
          host: space.host, port: space.port, realm: space.realm ?? "",
          scheme: space.authenticationMethod, isProxy: space.isProxy(),
          isSecure: space.protocol == "https")
      ) { [weak self] credential in
        if let credential {
          // `.none`: URLCredentialStorage never keeps it; the Keychain only on opt-in.
          completionHandler(
            .useCredential,
            URLCredential(
              user: credential.username, password: credential.password, persistence: .none))
        } else {
          completionHandler(.cancelAuthenticationChallenge, nil)
        }
        self?.pruneFinishedPrompts()
      }
      present(.authentication(prompt))
    default:
      completionHandler(.performDefaultHandling, nil)
    }
  }

  /// Certificate errors: evaluate the trust; an untrusted server becomes an interstitial prompt.
  private func serverTrust(
    _ challenge: URLAuthenticationChallenge,
    completionHandler:
      @escaping @MainActor @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    let space = challenge.protectionSpace
    guard let trust = space.serverTrust else {
      completionHandler(.performDefaultHandling, nil)
      return
    }
    var error: CFError?
    if SecTrustEvaluateWithError(trust, &error) {
      completionHandler(.performDefaultHandling, nil)
      return
    }
    let exception = "\(space.host):\(space.port)"
    if certificateExceptions.contains(exception) {
      completionHandler(.useCredential, URLCredential(trust: trust))
      return
    }
    let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate] ?? []
    let summary = chain.first.flatMap { SecCertificateCopySubjectSummary($0) as String? } ?? ""
    let issuer = chain.dropFirst().first.flatMap { SecCertificateCopySubjectSummary($0) as String? }
    var components = URLComponents()
    components.scheme = "https"
    components.host = space.host
    components.port = space.port == 443 ? nil : space.port
    let trustError = error.map { $0 as any Error as NSError }
    let prompt = BrowserCertificatePrompt(
      url: components.url,
      message: trustError?.localizedDescription ?? "The certificate is not trusted.",
      errorCode: trustError?.code ?? Int(errSecNotTrusted),
      subject: summary, issuer: issuer ?? summary, isOverridable: true
    ) { [weak self] proceed in
      if proceed {
        self?.certificateExceptions.insert(exception)
        completionHandler(.useCredential, URLCredential(trust: trust))
      } else {
        completionHandler(.cancelAuthenticationChallenge, nil)
      }
      self?.pruneFinishedPrompts()
    }
    present(.certificateError(prompt))
  }
}

/// Follows one `WKDownload`: asks for the destination, then reports progress.
final class SystemDownloadTracker: NSObject, WKDownloadDelegate {
  private weak var tab: SystemBrowserTab?
  private let download: WKDownload
  private var record: BrowserDownload?
  private var progressObservation: NSKeyValueObservation?

  init(tab: SystemBrowserTab, download: WKDownload) {
    self.tab = tab
    self.download = download
  }

  func download(
    _ download: WKDownload, decideDestinationUsing response: URLResponse,
    suggestedFilename: String, completionHandler: @escaping @MainActor @Sendable (URL?) -> Void
  ) {
    guard let tab else {
      completionHandler(nil)
      return
    }
    let total = response.expectedContentLength >= 0 ? response.expectedContentLength : nil
    let prompt = BrowserDownloadPrompt(
      url: response.url, suggestedName: suggestedFilename, mimeType: response.mimeType ?? "",
      totalBytes: total
    ) { [weak self, weak tab] destination in
      completionHandler(destination)
      tab?.pruneFinishedPrompts()
      guard let self, let destination else {
        self?.finish()
        return
      }
      self.started(destination: destination, response: response, name: suggestedFilename)
    }
    tab.present(.download(prompt))
  }

  private func started(destination: URL, response: URLResponse, name: String) {
    guard let tab else { return }
    let download = download
    let record = BrowserDownload(
      url: response.url, suggestedName: name, destination: destination, engine: .system,
      totalBytes: response.expectedContentLength >= 0 ? response.expectedContentLength : nil
    ) {
      download.cancel { _ in }  // Resume data is not kept; a cancelled download restarts.
    }
    self.record = record
    // Progress can change on any thread; the record is updated on the main actor.
    progressObservation = download.progress.observe(
      \.completedUnitCount, options: [.new], changeHandler: Self.progressHandler(self))
    tab.delegate?.tab(tab, didStart: record)
  }

  private static func progressHandler(_ tracker: SystemDownloadTracker)
    -> @Sendable (Progress, NSKeyValueObservedChange<Int64>) -> Void
  {
    { [weak tracker] progress, _ in
      let completed = progress.completedUnitCount
      let total = progress.totalUnitCount
      Task { @MainActor in
        tracker?.record?.receivedBytes = completed
        if total > 0 { tracker?.record?.totalBytes = total }
      }
    }
  }

  func downloadDidFinish(_ download: WKDownload) {
    record?.receivedBytes = record?.totalBytes ?? record?.receivedBytes ?? 0
    record?.state = .complete
    finish()
  }

  func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
    let nsError = error as NSError
    record?.state =
      nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
      ? .cancelled : .failed(error.localizedDescription)
    if record == nil {
      tab?.state.lastError = .downloadFailed(error.localizedDescription)
    }
    finish()
  }

  private func finish() {
    progressObservation = nil
    tab?.downloadTrackers[ObjectIdentifier(download)] = nil
  }
}

/// Page UI requests on WebKit: JavaScript dialogs, the open panel, camera and microphone, and
/// popups, mapped to the engine-neutral prompts.
extension SystemBrowserTab: WKUIDelegate {
  /// Queues `prompt` for the delegate, or denies it when there is none.
  func present(_ prompt: BrowserPrompt) {
    state.enqueue(prompt)
    guard let delegate else {
      Self.deny(prompt)
      state.lastError = .featureUnsupported(
        feature: "\(prompt.kindName) (no tab delegate)", engine: .system)
      return
    }
    delegate.tab(self, didRequest: prompt)
  }

  /// Drops answered prompts from the queue. Prompts are marked finished before their answer
  /// runs, so this is called from the answer.
  func pruneFinishedPrompts() {
    for prompt in state.pendingPrompts where prompt.base.isFinished {
      state.remove(prompt.base)
    }
  }

  func withdrawPrompts(reason: String) {
    for prompt in state.pendingPrompts {
      // WebKit raises an exception if a completion handler goes unanswered.
      Self.deny(prompt)
      prompt.base.withdraw(reason: reason)
      state.remove(prompt.base)
      delegate?.tab(self, didCancel: prompt)
    }
  }

  static func deny(_ prompt: BrowserPrompt) {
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

  private func dialog(
    _ kind: BrowserDialogKind, frame: WKFrameInfo, message: String, defaultText: String,
    answer: @escaping (Bool, String?) -> Void
  ) {
    let prompt = BrowserDialogPrompt(
      kind: kind, origin: Self.originURL(frame.securityOrigin), message: message,
      defaultText: defaultText
    ) { [weak self] accepted, text in
      answer(accepted, text)
      self?.pruneFinishedPrompts()
    }
    present(.dialog(prompt))
  }

  func webView(
    _ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
    initiatedByFrame frame: WKFrameInfo,
    completionHandler: @escaping @MainActor @Sendable () -> Void
  ) {
    dialog(.alert, frame: frame, message: message, defaultText: "") { _, _ in completionHandler() }
  }

  func webView(
    _ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
    initiatedByFrame frame: WKFrameInfo,
    completionHandler: @escaping @MainActor @Sendable (Bool) -> Void
  ) {
    dialog(.confirm, frame: frame, message: message, defaultText: "") { accepted, _ in
      completionHandler(accepted)
    }
  }

  func webView(
    _ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
    defaultText: String?, initiatedByFrame frame: WKFrameInfo,
    completionHandler: @escaping @MainActor @Sendable (String?) -> Void
  ) {
    let initial = defaultText ?? ""
    let answer: (Bool, String?) -> Void = { accepted, text in
      completionHandler(accepted ? (text ?? initial) : nil)
    }
    dialog(.prompt, frame: frame, message: prompt, defaultText: initial, answer: answer)
  }

  #if os(macOS)
    func webView(
      _ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
      initiatedByFrame frame: WKFrameInfo,
      // swiftlint:disable:next discouraged_optional_collection
      completionHandler: @escaping @MainActor @Sendable ([URL]?) -> Void  // WebKit's signature.
    ) {
      let mode: BrowserFileChooserMode =
        parameters.allowsDirectories
        ? .openFolder : parameters.allowsMultipleSelection ? .openMultiple : .open
      let prompt = BrowserFileChooserPrompt(
        mode: mode, allowedExtensions: [], allowedMIMETypes: [], suggestedName: ""
      ) { [weak self] urls in
        completionHandler(urls.isEmpty ? nil : urls)
        self?.pruneFinishedPrompts()
      }
      present(.fileChooser(prompt))
    }
  #endif

  func webView(
    _ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
    initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
    decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void
  ) {
    let permissions: BrowserPermissions =
      switch type {
      case .camera: .camera
      case .microphone: .microphone
      case .cameraAndMicrophone: [.camera, .microphone]
      @unknown default: .other
      }
    let prompt = BrowserPermissionPrompt(
      origin: BrowserPermissionStore.origin(of: Self.originURL(origin)), permissions: permissions
    ) { [weak self] answer in
      decisionHandler(answer == .allow ? .grant : .deny)
      self?.pruneFinishedPrompts()
    }
    present(.permission(prompt))
  }

  /// window.open and target=_blank: a new tab on WebKit's configuration, so `window.opener`
  /// works.
  func webView(
    _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
    for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
  ) -> WKWebView? {
    let url = navigationAction.request.url
    if popupPolicy == .block {
      blockPopup(url: url, reason: "Popups are blocked for this tab.")
      return nil
    }
    if let urlPolicy, let url, case .deny(let reason) = urlPolicy.evaluate(url) {
      state.lastError = .navigationBlocked(url: url, reason: reason)
      return nil
    }
    guard let delegate else {
      blockPopup(url: url, reason: "No tab delegate shows popups.")
      return nil
    }
    let popup = SystemBrowserTab(profile: profile, configuration: configuration)
    popup.popupPolicy = popupPolicy
    popup.urlPolicy = urlPolicy
    var size: CGSize?
    if let width = windowFeatures.width?.doubleValue,
      let height = windowFeatures.height?.doubleValue
    {
      size = CGSize(width: width, height: height)
    }
    let disposition: BrowserPopupDisposition =
      size != nil || windowFeatures.toolbarsVisibility?.boolValue == false ? .popup : .foregroundTab
    delegate.tab(
      self,
      didOpen: BrowserPopup(
        tab: popup, opener: self, targetURL: url, disposition: disposition, requestedSize: size))
    return popup.webView
  }

  func webViewDidClose(_ webView: WKWebView) {
    close()  // window.close() from the page; the app's window or tab observes `isClosed`.
  }

  private func blockPopup(url: URL?, reason: String) {
    let blocked = BrowserBlockedPopup(url: url, reason: reason)
    state.lastBlockedPopup = blocked
    delegate?.tab(self, didBlock: blocked)
  }

  static func originURL(_ origin: WKSecurityOrigin) -> URL? {
    var components = URLComponents()
    components.scheme = origin.protocol
    components.host = origin.host
    components.port = origin.port == 0 ? nil : origin.port
    return components.url
  }
}

/// Agent input on WebKit. WKWebView has no public API for synthetic trusted input, so events
/// are dispatched from script: pages see `isTrusted == false`, and default actions come from
/// `click()`, `execCommand('insertText')` and `requestSubmit()`. Nothing reaches app chrome.
final class SystemAgentInput: BrowserAgentInput {
  private weak var tab: SystemBrowserTab?

  init(tab: SystemBrowserTab) {
    self.tab = tab
  }

  var isRendererDirect: Bool { false }
  var needsHostWindow: Bool { true }

  func prepareForAgent(viewport: CGSize) {
    tab?.platformView.frame = CGRect(origin: .zero, size: viewport)
  }

  private func run(_ script: String) async throws(BrowserError) {
    guard let tab else { throw .tabClosed }
    let result = try await tab.evaluateJavaScript(script)
    if case .string(let message) = result, message.hasPrefix("error:") {
      throw .agentActionFailed(String(message.dropFirst("error:".count)))
    }
  }

  func click(at point: CGPoint, clickCount: Int) async throws(BrowserError) {
    try await run(
      """
      (() => {
        const x = \(point.x), y = \(point.y), detail = \(max(1, clickCount));
        const el = document.elementFromPoint(x, y);
        if (!el) return 'error:no element at (' + x + ', ' + y + ')';
        const init = { bubbles: true, cancelable: true, composed: true, clientX: x, clientY: y,
                       view: window, detail, button: 0 };
        el.dispatchEvent(new PointerEvent('pointerdown', init));
        el.dispatchEvent(new MouseEvent('mousedown', init));
        if (typeof el.focus === 'function') el.focus();
        el.dispatchEvent(new PointerEvent('pointerup', init));
        el.dispatchEvent(new MouseEvent('mouseup', init));
        el.click();
        return 'ok';
      })()
      """)
  }

  func scroll(at point: CGPoint, deltaX: Double, deltaY: Double) async throws(BrowserError) {
    try await run(
      """
      (() => {
        const el = document.elementFromPoint(\(point.x), \(point.y));
        let target = el;
        while (target && target !== document.body && target.scrollHeight <= target.clientHeight)
          target = target.parentElement;
        (target && target !== document.body ? target : window).scrollBy(\(deltaX), \(deltaY));
        return 'ok';
      })()
      """)
  }

  func insertText(_ text: String) async throws(BrowserError) {
    let quoted = try Self.jsString(text)
    try await run(
      """
      (() => {
        const el = document.activeElement;
        if (!el || el === document.body) return 'error:no element is focused';
        if (document.execCommand('insertText', false, \(quoted))) return 'ok';
        const setter = Object.getOwnPropertyDescriptor(Object.getPrototypeOf(el), 'value')?.set;
        if (!setter) return 'error:the focused element is not editable';
        setter.call(el, (el.value || '') + \(quoted));
        el.dispatchEvent(new Event('input', { bubbles: true }));
        el.dispatchEvent(new Event('change', { bubbles: true }));
        return 'ok';
      })()
      """)
  }

  func press(_ key: BrowserAgentKey, modifiers: BrowserAgentModifiers) async throws(BrowserError) {
    if case .character(let character) = key, modifiers.isEmpty {
      try await insertText(String(character))
      return
    }
    let domKey = try Self.jsString(key.domKey)
    try await run(
      """
      (() => {
        const el = document.activeElement || document.body;
        const init = { key: \(domKey), bubbles: true, cancelable: true,
                       shiftKey: \(modifiers.contains(.shift)),
                       ctrlKey: \(modifiers.contains(.control)),
                       altKey: \(modifiers.contains(.option)),
                       metaKey: \(modifiers.contains(.command)) };
        const proceed = el.dispatchEvent(new KeyboardEvent('keydown', init));
        el.dispatchEvent(new KeyboardEvent('keyup', init));
        if (!proceed) return 'ok';
        if (init.key === 'Enter' && el.form && el.tagName !== 'TEXTAREA') el.form.requestSubmit();
        if (init.key === 'Backspace') document.execCommand('delete');
        if (init.key === 'Delete') document.execCommand('forwardDelete');
        return 'ok';
      })()
      """)
  }

  /// A JavaScript string literal for `text`.
  static func jsString(_ text: String) throws(BrowserError) -> String {
    try AgentBrowserScripts.literal(text)
  }
}
