internal import Foundation
public import Observation
internal import OmnigentPlatform
internal import os
#if os(macOS)
  public import AppKit
  internal import UniformTypeIdentifiers
#else
  internal import UIKit
#endif
/// Presents native sheets for page prompts, permissions, downloads, certs, and popups.
@Observable public final class BrowserPromptPresenter: BrowserTabDelegate {
  /// The app-wide presenter.
  public static let shared = BrowserPromptPresenter()
  /// Remembered permission decisions.
  @ObservationIgnored public let permissionStore: BrowserPermissionStore
  /// Where opted-in HTTP passwords live.
  @ObservationIgnored public let credentialStore: any BrowserCredentialStore
  /// Download folder and ask-first setting.
  public let downloadSettings: BrowserDownloadSettings
  /// The downloads list.
  public let downloadCenter: BrowserDownloadCenter
  /// Whether users may proceed past overridable certificate errors.
  public var allowsCertificateOverrides: Bool
  /// Opens a popup tab. When nil, macOS opens it in a new window.
  @ObservationIgnored public var onOpenPopup: ((BrowserPopup) -> Void)?
  /// Certificate interstitials by tab, shown by `BrowserView` over the page.
  public private(set) var interstitials: [ObjectIdentifier: BrowserCertificatePrompt] = [:]
  @ObservationIgnored var queue: [(tab: any BrowserTab, prompt: BrowserPrompt)] = []
  /// The prompt whose sheet is up, if any.
  @ObservationIgnored public internal(set) var presentedPrompt: BrowserPrompt?
  @ObservationIgnored var presentedSheet: AnyObject?
  /// Creates a presenter.
  public init(permissionStore: BrowserPermissionStore = .shared, credentialStore: any BrowserCredentialStore = KeychainBrowserCredentialStore.shared, downloadSettings: BrowserDownloadSettings = BrowserDownloadSettings(), downloadCenter: BrowserDownloadCenter = .shared, allowsCertificateOverrides: Bool = true) {
    (self.permissionStore, self.credentialStore, self.downloadSettings, self.downloadCenter, self.allowsCertificateOverrides) = (permissionStore, credentialStore, downloadSettings, downloadCenter, allowsCertificateOverrides)
  }
  /// The certificate interstitial to show over `tab`, if any.
  public func interstitial(for tab: any BrowserTab) -> BrowserCertificatePrompt? { interstitials[ObjectIdentifier(tab)] }
  /// Answers an interstitial.
  public func resolveInterstitial(for tab: any BrowserTab, proceed: Bool) {
    guard let prompt = interstitials.removeValue(forKey: ObjectIdentifier(tab)) else { return }
    if !proceed { prompt.cancel() }
    else if !allowsCertificateOverrides {
      prompt.cancel()
      tab.state.report(.notAllowed("Proceeding past certificate errors is turned off."))
    } else { do { try prompt.proceed() } catch { tab.state.report(error) } }
  }
  /// Answers from remembered decisions or settings, or queues a native sheet.
  public func tab(_ tab: any BrowserTab, didRequest prompt: BrowserPrompt) {
    switch prompt {
    case .permission(let permission) where decidePermissionWithoutAsking(permission, tab: tab): return
    case .download(let download) where !downloadSettings.askBeforeDownload: saveWithoutAsking(download, tab: tab)
    case .certificateError(let certificate):
      let key = ObjectIdentifier(tab)
      if let existing = interstitials[key], existing.id != certificate.id { existing.cancel() }
      interstitials[key] = certificate
    default:
      queue.append((tab, prompt))
      presentNext()
    }
  }
  /// Drops a withdrawn prompt and closes its sheet.
  public func tab(_ tab: any BrowserTab, didCancel prompt: BrowserPrompt) {
    queue.removeAll { $0.prompt.id == prompt.id }
    if case .certificateError = prompt, interstitials[ObjectIdentifier(tab)]?.id == prompt.id {
      interstitials[ObjectIdentifier(tab)] = nil
    }
    if presentedPrompt?.id == prompt.id { dismissPresentedSheet() }
  }
  /// Hands the popup to `onOpenPopup`, or opens it in a window.
  public func tab(_ tab: any BrowserTab, didOpen popup: BrowserPopup) {
    popup.tab.delegate = self
    if let onOpenPopup { onOpenPopup(popup) } else { openInWindow(popup) }
  }
  /// Logs the block; `BrowserView` shows the tab's `lastBlockedPopup`.
  public func tab(_ tab: any BrowserTab, didBlock popup: BrowserBlockedPopup) { Logger.presenter.info("Blocked a popup for \(popup.url?.absoluteString ?? "-", privacy: .public): \(popup.reason, privacy: .public)") }
  /// Adds the download to the downloads list.
  public func tab(_ tab: any BrowserTab, didStart download: BrowserDownload) {
    download.profileIdentifier = tab.profile.identifier
    downloadCenter.add(download)
  }
  static func host(_ url: URL?) -> String { url?.cleanHost ?? url?.absoluteString ?? "This page" }
  static func dialogCopy(_ prompt: BrowserDialogPrompt) -> (title: String, message: String) { prompt.kind == .beforeUnload ? ("Leave this page?", "Changes you made may not be saved.") : ("\(host(prompt.origin)) says", prompt.message) }
  static func permissionCopy(_ prompt: BrowserPermissionPrompt, persistent: Bool) -> (title: String, message: String) { ("\(prompt.origin) wants to use your \(prompt.permissions.names.joined(separator: " and ")).", persistent ? "Your choice is remembered for this site." : "Your choice is remembered until this private session ends.") }
  static func authCopy(_ space: BrowserProtectionSpace) -> (title: String, message: String) { ("Sign in to \(space.host)", (space.isProxy ? "The proxy " : "The server ") + "requires a user name and password." + (space.realm.isEmpty ? "" : " (\(space.realm))") + (space.isSecure ? "" : " Your password is sent without encryption.")) }
  private func decidePermissionWithoutAsking(_ prompt: BrowserPermissionPrompt, tab: any BrowserTab) -> Bool {
    if prompt.permissions.contains(.other) || prompt.permissions.isEmpty {
      prompt.deny()
      return true
    }
    guard let decision = permissionStore.decision(for: prompt.permissions, origin: prompt.origin, profile: tab.profile) else { return false }
    if decision == .allow { prompt.allow() } else { prompt.deny() }
    return true
  }
  private func saveWithoutAsking(_ prompt: BrowserDownloadPrompt, tab: any BrowserTab) {
    do {
      try FileManager.default.createDirectory(at: downloadSettings.directory, withIntermediateDirectories: true)
      prompt.save(to: downloadSettings.uniqueDestination(for: prompt.suggestedName))
    } catch {
      prompt.cancel()
      tab.state.report(.downloadFailed("The download folder is unavailable: \(error.localizedDescription)"))
    }
  }
  func recordPermission(_ prompt: BrowserPermissionPrompt, allowed: Bool, remember: Bool, tab: any BrowserTab) {
    if remember { permissionStore.record(allowed ? .allow : .deny, for: prompt.permissions, origin: prompt.origin, profile: tab.profile) }
    if allowed { prompt.allow() } else { prompt.deny() }
  }
  func rememberCredential(_ credential: BrowserCredential, for prompt: BrowserAuthPrompt, tab: any BrowserTab) {
    guard tab.profile.persistence == .persistent else { return }
    do { try credentialStore.save(credential, for: prompt.space) } catch { tab.state.report(error) }
  }
  func storedCredential(for prompt: BrowserAuthPrompt, tab: any BrowserTab) -> BrowserCredential? {
    guard tab.profile.persistence == .persistent else { return nil }
    do { return try credentialStore.credential(for: prompt.space) } catch { tab.state.report(error) }
    return nil
  }
  func sheetDidEnd(for id: UUID) {
    guard presentedPrompt?.id == id else { return }
    (presentedPrompt, presentedSheet) = (nil, nil)
    presentNext()
  }
  private func presentNext() {
    guard presentedPrompt == nil else { return }
    while !queue.isEmpty {
      let (tab, prompt) = queue.removeFirst()
      guard !prompt.base.isFinished else { continue }
      presentedPrompt = prompt
      if showSheet(prompt, for: tab) { return }
      presentedPrompt = nil
    }
  }
  func denyUnshowable(_ prompt: BrowserPrompt, tab: any BrowserTab, reason: String) {
    prompt.cancelOrDeny()
    tab.state.report(.featureUnsupported(feature: "\(prompt.kindName): \(reason)", engine: tab.engineKind))
  }
}
extension Logger { static let presenter = Logger.browser("presenter") }
#if os(macOS)
  extension BrowserPromptPresenter {
    /// The alert on screen, for tests and proofs that drive the sheet.
    public var presentedAlert: NSAlert? { presentedSheet as? NSAlert }
    /// The open or save panel on screen, for tests and proofs.
    public var presentedPanel: NSSavePanel? { presentedSheet as? NSSavePanel }
    func showSheet(_ prompt: BrowserPrompt, for tab: any BrowserTab) -> Bool {
      guard let window = tab.platformView.window else {
        denyUnshowable(prompt, tab: tab, reason: "the tab is not in a window")
        return false
      }
      switch prompt {
      case .dialog(let dialog): showDialog(dialog, in: window)
      case .permission(let permission): showPermission(permission, tab: tab, in: window)
      case .fileChooser(let chooser): showFileChooser(chooser, in: window)
      case .download(let download): showSavePanel(download, in: window)
      case .authentication(let auth): showAuth(auth, tab: tab, in: window)
      case .color(let color):
        let observer = ColorPanelObserver(prompt: color) { [weak self, id = color.id] in self?.sheetDidEnd(for: id) }
        presentedSheet = observer
        observer.show()
      case .certificateError: return false
      }
      return true
    }
    func dismissPresentedSheet() {
      if let alert = presentedAlert, let parent = alert.window.sheetParent { parent.endSheet(alert.window, returnCode: .cancel) }
      else if let panel = presentedPanel { panel.cancel(nil) }
      else if presentedSheet is ColorPanelObserver { NSColorPanel.shared.close() }
    }
    private func finishModal(_ sheet: AnyObject, for id: UUID, _ done: @escaping @MainActor (NSApplication.ModalResponse) -> Void) -> @Sendable (NSApplication.ModalResponse) -> Void {
      presentedSheet = sheet
      return { [weak self] response in MainActor.assumeIsolated {
        done(response)
        self?.sheetDidEnd(for: id)
      } }
    }
    private func makeAlert(_ copy: (title: String, message: String), buttons: [String]) -> NSAlert {
      let alert = NSAlert()
      (alert.messageText, alert.informativeText) = (copy.title, copy.message)
      buttons.forEach { alert.addButton(withTitle: $0) }
      return alert
    }
    private func makeField(_ text: String, placeholder: String? = nil, secure: Bool = false, id: String) -> NSTextField {
      let field = secure ? NSSecureTextField(string: text) : NSTextField(string: text)
      field.placeholderString = placeholder
      field.identify(id)
      return field
    }
    private func showDialog(_ prompt: BrowserDialogPrompt, in window: NSWindow) {
      let accept = prompt.kind == .beforeUnload ? "Leave" : "OK"
      let alert = makeAlert(Self.dialogCopy(prompt), buttons: prompt.kind == .alert ? [accept] : [accept, "Cancel"])
      let field = prompt.kind == .prompt ? makeField(prompt.defaultText, id: "browser.dialog.text") : nil
      if let field { (field.frame, alert.accessoryView, alert.window.initialFirstResponder) = (NSRect(x: 0, y: 0, width: 300, height: 24), field, field) }
      alert.beginSheetModal(for: window, completionHandler: finishModal(alert, for: prompt.id) { if $0 == .alertFirstButtonReturn { prompt.accept(text: field?.stringValue) } else { prompt.cancel() } })
    }
    private func showPermission(_ prompt: BrowserPermissionPrompt, tab: any BrowserTab, in window: NSWindow) {
      let alert = makeAlert(Self.permissionCopy(prompt, persistent: tab.profile.persistence == .persistent), buttons: ["Allow", "Don't Allow"])
      alert.showsSuppressionButton = true
      if let button = alert.suppressionButton { (button.title, button.state) = ("Remember for this site", .on) }
      alert.beginSheetModal(for: window, completionHandler: finishModal(alert, for: prompt.id) { [weak self] response in
        guard !prompt.isFinished else { return }
        if response == .alertFirstButtonReturn || response == .alertSecondButtonReturn {
          self?.recordPermission(prompt, allowed: response == .alertFirstButtonReturn, remember: alert.suppressionButton?.state == .on, tab: tab)
        } else { prompt.dismiss() }
      })
    }
    private func showAuth(_ prompt: BrowserAuthPrompt, tab: any BrowserTab, in window: NSWindow) {
      let (alert, stored) = (makeAlert(Self.authCopy(prompt.space), buttons: ["Sign In", "Cancel"]), storedCredential(for: prompt, tab: tab))
      let username = makeField(stored?.username ?? "", placeholder: "User name", id: "browser.auth.username")
      let password = makeField(stored?.password ?? "", placeholder: "Password", secure: true, id: "browser.auth.password")
      let remember = NSButton(checkboxWithTitle: "Remember in Keychain", target: nil, action: nil)
      (remember.state, remember.isHidden) = (stored == nil ? .off : .on, tab.profile.persistence != .persistent)
      let stack = NativeStack(.vertical, spacing: 6, views: [username, password, remember])
      (stack.frame, alert.accessoryView, alert.window.initialFirstResponder) = (CGRect(x: 0, y: 0, width: 300, height: 84), stack, username)
      alert.beginSheetModal(for: window, completionHandler: finishModal(alert, for: prompt.id) { [weak self] response in
        if response == .alertFirstButtonReturn {
          let credential = BrowserCredential(username: username.stringValue, password: password.stringValue)
          if remember.state == .on, !remember.isHidden { self?.rememberCredential(credential, for: prompt, tab: tab) }
          prompt.respond(credential)
        } else { prompt.cancel() }
      })
    }
    private func showFileChooser(_ prompt: BrowserFileChooserPrompt, in window: NSWindow) {
      let panel: NSSavePanel
      if prompt.mode == .save {
        panel = NSSavePanel()
        panel.nameFieldStringValue = prompt.suggestedName
      } else {
        let open = NSOpenPanel()
        (open.canChooseFiles, open.canChooseDirectories, open.allowsMultipleSelection) = (prompt.mode != .openFolder, prompt.mode == .openFolder, prompt.mode == .openMultiple)
        panel = open
      }
      let types = Self.contentTypes(prompt)
      if !types.isEmpty { panel.allowedContentTypes = types }
      panel.beginSheetModal(for: window, completionHandler: finishModal(panel, for: prompt.id) { response in
        let urls = response == .OK ? ((panel as? NSOpenPanel)?.urls ?? panel.url.map { [$0] } ?? []) : []
        if urls.isEmpty { prompt.cancel() } else { prompt.choose(urls) }
      })
    }
    static func contentTypes(_ prompt: BrowserFileChooserPrompt) -> [UTType] {
      let wildcards: [String: UTType] = ["image": .image, "video": .movie, "audio": .audio, "text": .text]
      return prompt.allowedExtensions.compactMap { UTType(filenameExtension: $0) } + prompt.allowedMIMETypes.compactMap { mime in
        mime.hasSuffix("/*") ? (wildcards[String(mime.dropLast(2))] ?? .item) : UTType(mimeType: mime)
      }
    }
    private func showSavePanel(_ prompt: BrowserDownloadPrompt, in window: NSWindow) {
      let panel = NSSavePanel()
      (panel.nameFieldStringValue, panel.directoryURL, panel.message) = (BrowserDownloadSettings.safeFileName(prompt.suggestedName), downloadSettings.directory, "Save the download from \(Self.host(prompt.url))")
      panel.beginSheetModal(for: window, completionHandler: finishModal(panel, for: prompt.id) { if $0 == .OK, let url = panel.url { prompt.save(to: url) } else { prompt.cancel() } })
    }
    func openInWindow(_ popup: BrowserPopup) { BrowserPopupWindowController.open(popup, presenter: self) }
  }
  final class ColorPanelObserver: NSObject {
    let prompt: BrowserColorPrompt
    private let onEnd: () -> Void
    private var observer: (any NSObjectProtocol)?
    init(prompt: BrowserColorPrompt, onEnd: @escaping () -> Void) { (self.prompt, self.onEnd) = (prompt, onEnd) }
    func show() {
      let panel = NSColorPanel.shared
      (panel.color, panel.showsAlpha) = (Self.color(hex: prompt.initialColor) ?? .black, false)
      observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: panel, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.finish() } }
      panel.orderFront(nil)
    }
    func finish() {
      if let observer { NotificationCenter.default.removeObserver(observer) }
      observer = nil
      prompt.choose(Self.hex(NSColorPanel.shared.color))
      onEnd()
    }
    static func hex(_ color: NSColor) -> String {
      let rgb = color.usingColorSpace(.sRGB) ?? .black
      return "#" + [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map { String(format: "%02x", min(255, max(0, Int(($0 * 255).rounded())))) }.joined()
    }
    static func color(hex: String) -> NSColor? {
      guard hex.count == 7, hex.first == "#", let value = Int(hex.dropFirst(), radix: 16) else { return nil }
      return NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255, blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }
  }
  final class BrowserPopupWindowController: NSWindowController, NSWindowDelegate {
    private static var open: [BrowserPopupWindowController] = []
    private let tab: any BrowserTab
    private let observation = NativeObservation()
    static func open(_ popup: BrowserPopup, presenter: BrowserPromptPresenter) {
      let controller = BrowserPopupWindowController(popup: popup, presenter: presenter)
      open.append(controller)
      controller.showWindow(nil)
    }
    private init(popup: BrowserPopup, presenter: BrowserPromptPresenter) {
      tab = popup.tab
      let window = NSWindow(contentRect: NSRect(origin: .zero, size: popup.requestedSize ?? CGSize(width: 900, height: 700)), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
      let controller = BrowserController(adopting: popup.tab, preferences: BrowserPreferences(defaultEngine: popup.tab.engineKind, allowedEngines: [popup.tab.engineKind]), provider: PopupProvider(tab: popup.tab), presenter: presenter)
      (window.title, window.isReleasedWhenClosed, window.contentMinSize, window.contentView) = (popup.targetURL?.cleanHost ?? "New Window", false, CGSize(width: 320, height: 240), BrowserView(controller: controller, showsToolbar: !popup.disposition.wantsWindow))
      window.center()
      super.init(window: window)
      window.delegate = self
      observation.bind { popup.tab.state.isClosed } update: { [weak self] closed in if closed { self?.window?.close() } }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func windowWillClose(_ notification: Notification) {
      tab.close()
      Self.open.removeAll { $0 === self }
    }
  }
  final class PopupProvider: BrowserEngineProvider {
    private let tab: any BrowserTab
    init(tab: any BrowserTab) { self.tab = tab }
    var offeredEngines: [BrowserEngineKind] { [tab.engineKind] }
    func availability(of kind: BrowserEngineKind) -> BrowserEngineAvailability { kind == tab.engineKind ? .available : .unavailable(.engineNotBundled(kind, reason: "Popup windows keep their engine.")) }
    func engine(for kind: BrowserEngineKind) throws(BrowserError) -> any BrowserEngine { throw .engineNotBundled(kind, reason: "Popup windows keep their engine.") }
  }
#else
  extension BrowserPromptPresenter {
    func showSheet(_ prompt: BrowserPrompt, for tab: any BrowserTab) -> Bool {
      if case .download(let download) = prompt {
        saveWithoutAsking(download, tab: tab)
        return false
      }
      guard let root = tab.platformView.containingController ?? tab.platformView.window?.rootViewController else {
        denyUnshowable(prompt, tab: tab, reason: "the tab is not in a window")
        return false
      }
      var presenter = root
      while let next = presenter.presentedViewController { presenter = next }
      guard !presenter.isBeingDismissed, !presenter.isBeingPresented else {
        denyUnshowable(prompt, tab: tab, reason: "a modal transition is already in progress")
        return false
      }
      let alert: UIAlertController
      switch prompt {
      case .dialog(let dialog): alert = dialogAlert(dialog)
      case .permission(let permission): alert = permissionAlert(permission, tab: tab)
      case .authentication(let auth): alert = authAlert(auth, tab: tab)
      case .download, .fileChooser, .color, .certificateError:
        denyUnshowable(prompt, tab: tab, reason: "not supported on this platform")
        return false
      }
      presentedSheet = alert
      presenter.present(alert, animated: true)
      return true
    }
    func dismissPresentedSheet() {
      guard let id = presentedPrompt?.id else { return }
      guard let alert = presentedSheet as? UIAlertController, let presenter = alert.presentingViewController else {
        sheetDidEnd(for: id)
        return
      }
      let finish: @Sendable () -> Void = { [weak self] in MainActor.assumeIsolated { self?.sheetDidEnd(for: id) } }
      if alert.presentedViewController != nil {
        presenter.dismiss(animated: true, completion: finish)
      } else {
        alert.dismiss(animated: true, completion: finish)
      }
    }
    func openInWindow(_ popup: BrowserPopup) {
      if let url = popup.targetURL { popup.opener.load(url) }
      popup.tab.close()
    }
    private func makeAlert(_ copy: (title: String, message: String)) -> UIAlertController { UIAlertController(title: copy.title, message: copy.message, preferredStyle: .alert) }
    private func addAction(to alert: UIAlertController, for id: UUID, _ title: String, _ style: UIAlertAction.Style, _ run: @escaping @MainActor () -> Void) {
      alert.addAction(UIAlertAction(title: title, style: style) { [weak self] _ in MainActor.assumeIsolated {
        run()
        self?.sheetDidEnd(for: id)
      } })
    }
    private func addField(to alert: UIAlertController, placeholder: String? = nil, text: String?, secure: Bool = false, id: String) {
      alert.addTextField {
        ($0.placeholder, $0.text, $0.isSecureTextEntry) = (placeholder, text, secure)
        $0.identify(id)
      }
    }
    private func dialogAlert(_ prompt: BrowserDialogPrompt) -> UIAlertController {
      let alert = makeAlert(Self.dialogCopy(prompt))
      if prompt.kind == .prompt { addField(to: alert, text: prompt.defaultText, id: "browser.dialog.text") }
      addAction(to: alert, for: prompt.id, prompt.kind == .beforeUnload ? "Leave" : "OK", .default) { [weak alert] in prompt.accept(text: alert?.textFields?.first?.text) }
      if prompt.kind != .alert { addAction(to: alert, for: prompt.id, "Cancel", .cancel) { prompt.cancel() } }
      return alert
    }
    private func permissionAlert(_ prompt: BrowserPermissionPrompt, tab: any BrowserTab) -> UIAlertController {
      let alert = makeAlert(Self.permissionCopy(prompt, persistent: tab.profile.persistence == .persistent))
      addAction(to: alert, for: prompt.id, "Allow", .default) { [weak self] in self?.recordPermission(prompt, allowed: true, remember: true, tab: tab) }
      addAction(to: alert, for: prompt.id, "Don't Allow", .cancel) { [weak self] in self?.recordPermission(prompt, allowed: false, remember: true, tab: tab) }
      return alert
    }
    private func authAlert(_ prompt: BrowserAuthPrompt, tab: any BrowserTab) -> UIAlertController {
      let (alert, stored) = (makeAlert(Self.authCopy(prompt.space)), storedCredential(for: prompt, tab: tab))
      addField(to: alert, placeholder: "User name", text: stored?.username, id: "browser.auth.username")
      addField(to: alert, placeholder: "Password", text: stored?.password, secure: true, id: "browser.auth.password")
      addAction(to: alert, for: prompt.id, "Sign In", .default) { [weak alert] in prompt.respond(BrowserCredential(username: alert?.textFields?.first?.text ?? "", password: alert?.textFields?.last?.text ?? "")) }
      addAction(to: alert, for: prompt.id, "Cancel", .cancel) { prompt.cancel() }
      return alert
    }
  }
#endif
