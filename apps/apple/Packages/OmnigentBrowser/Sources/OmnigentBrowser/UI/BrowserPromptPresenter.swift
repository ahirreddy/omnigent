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

/// The app's browser UI for every engine: answers page prompts with native sheets, remembers
/// permission decisions per profile and origin, routes downloads, shows certificate interstitials
/// and opens popups. `BrowserController` makes it the delegate of the tabs it creates.
@Observable
public final class BrowserPromptPresenter: BrowserTabDelegate {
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
  /// Prompts waiting for a sheet slot, per window.
  @ObservationIgnored var queue: [(tab: any BrowserTab, prompt: BrowserPrompt)] = []
  /// The prompt whose sheet is up, if any.
  @ObservationIgnored public internal(set) var presentedPrompt: BrowserPrompt?
  /// Platform objects for the presented sheet (NSAlert, panels), for dismissal and tests.
  @ObservationIgnored var presentedSheet: AnyObject?

  /// Creates a presenter.
  public init(
    permissionStore: BrowserPermissionStore = .shared,
    credentialStore: any BrowserCredentialStore = KeychainBrowserCredentialStore.shared,
    downloadSettings: BrowserDownloadSettings = BrowserDownloadSettings(),
    downloadCenter: BrowserDownloadCenter = .shared,
    allowsCertificateOverrides: Bool = true
  ) {
    self.permissionStore = permissionStore
    self.credentialStore = credentialStore
    self.downloadSettings = downloadSettings
    self.downloadCenter = downloadCenter
    self.allowsCertificateOverrides = allowsCertificateOverrides
  }

  /// The certificate interstitial to show over `tab`, if any.
  public func interstitial(for tab: any BrowserTab) -> BrowserCertificatePrompt? {
    interstitials[ObjectIdentifier(tab)]
  }

  /// Answers an interstitial.
  public func resolveInterstitial(for tab: any BrowserTab, proceed: Bool) {
    guard let prompt = interstitials.removeValue(forKey: ObjectIdentifier(tab)) else { return }
    guard proceed else {
      prompt.cancel()
      return
    }
    guard allowsCertificateOverrides else {
      prompt.cancel()
      tab.state.report(.notAllowed("Proceeding past certificate errors is turned off."))
      return
    }
    do { try prompt.proceed() } catch { tab.state.report(error) }
  }

  // MARK: BrowserTabDelegate

  /// Answers from remembered decisions or settings, or queues a native sheet.
  public func tab(_ tab: any BrowserTab, didRequest prompt: BrowserPrompt) {
    switch prompt {
    case .permission(let permission):
      if decidePermissionWithoutAsking(permission, tab: tab) { return }
    case .download(let download):
      if !downloadSettings.askBeforeDownload {
        saveWithoutAsking(download, tab: tab)
        return
      }
    case .certificateError(let certificate):
      interstitials[ObjectIdentifier(tab)] = certificate
      return
    default: break
    }
    queue.append((tab, prompt))
    presentNext()
  }

  /// Drops a withdrawn prompt and closes its sheet.
  public func tab(_ tab: any BrowserTab, didCancel prompt: BrowserPrompt) {
    queue.removeAll { $0.prompt.id == prompt.id }
    if case .certificateError = prompt { interstitials[ObjectIdentifier(tab)] = nil }
    if presentedPrompt?.id == prompt.id { dismissPresentedSheet() }
  }

  /// Hands the popup to `onOpenPopup`, or opens it in a window.
  public func tab(_ tab: any BrowserTab, didOpen popup: BrowserPopup) {
    popup.tab.delegate = self
    if let onOpenPopup {
      onOpenPopup(popup)
      return
    }
    openInWindow(popup)
  }

  /// Logs the block; `BrowserView` shows the tab's `lastBlockedPopup`.
  public func tab(_ tab: any BrowserTab, didBlock popup: BrowserBlockedPopup) {
    Logger.presenter.info(
      "Blocked a popup for \(popup.url?.absoluteString ?? "-", privacy: .public): \(popup.reason, privacy: .public)"
    )
  }

  /// Adds the download to the downloads list.
  public func tab(_ tab: any BrowserTab, didStart download: BrowserDownload) {
    download.profileIdentifier = tab.profile.identifier
    downloadCenter.add(download)
  }

  // MARK: Shared Copy & Decisions

  static func host(_ url: URL?) -> String {
    url?.host(percentEncoded: false) ?? url?.absoluteString ?? "This page"
  }

  static func dialogCopy(_ prompt: BrowserDialogPrompt) -> (
    title: String, message: String, accept: String
  ) {
    prompt.kind == .beforeUnload
      ? ("Leave this page?", "Changes you made may not be saved.", "Leave")
      : ("\(host(prompt.origin)) says", prompt.message, "OK")
  }

  static func permissionCopy(_ prompt: BrowserPermissionPrompt, persistent: Bool) -> (
    title: String, message: String
  ) {
    let names = prompt.permissions.names.joined(separator: " and ")
    return (
      "\(prompt.origin) wants to use your \(names).",
      persistent
        ? "Your choice is remembered for this site."
        : "Your choice is remembered until this private session ends."
    )
  }

  static func authCopy(_ space: BrowserProtectionSpace) -> (title: String, message: String) {
    (
      "Sign in to \(space.host)",
      (space.isProxy ? "The proxy " : "The server ") + "requires a user name and password."
        + (space.realm.isEmpty ? "" : " (\(space.realm))")
        + (space.isSecure ? "" : " Your password is sent without encryption.")
    )
  }

  private func decidePermissionWithoutAsking(_ prompt: BrowserPermissionPrompt, tab: any BrowserTab)
    -> Bool
  {
    if prompt.permissions.contains(.other) || prompt.permissions.isEmpty {
      prompt.deny()
      return true
    }
    switch permissionStore.decision(
      for: prompt.permissions, origin: prompt.origin, profile: tab.profile)
    {
    case .allow:
      prompt.allow()
      return true
    case .deny:
      prompt.deny()
      return true
    case nil:
      return false
    }
  }

  private func saveWithoutAsking(_ prompt: BrowserDownloadPrompt, tab: any BrowserTab) {
    do {
      try FileManager.default.createDirectory(
        at: downloadSettings.directory, withIntermediateDirectories: true)
    } catch {
      prompt.cancel()
      tab.state.report(
        .downloadFailed("The download folder is unavailable: \(error.localizedDescription)"))
      return
    }
    prompt.save(to: downloadSettings.uniqueDestination(for: prompt.suggestedName))
  }

  /// Records the answer to a permission sheet.
  func recordPermission(
    _ prompt: BrowserPermissionPrompt, allowed: Bool, remember: Bool, tab: any BrowserTab
  ) {
    if remember {
      permissionStore.record(
        allowed ? .allow : .deny, for: prompt.permissions, origin: prompt.origin,
        profile: tab.profile)
    }
    if allowed { prompt.allow() } else { prompt.deny() }
  }

  /// Saves opted-in credentials; never for ephemeral profiles.
  func rememberCredential(
    _ credential: BrowserCredential, for prompt: BrowserAuthPrompt, tab: any BrowserTab
  ) {
    guard tab.profile.persistence == .persistent else { return }
    do { try credentialStore.save(credential, for: prompt.space) } catch { tab.state.report(error) }
  }

  /// A stored credential to prefill, reporting Keychain errors on the tab.
  func storedCredential(for prompt: BrowserAuthPrompt, tab: any BrowserTab) -> BrowserCredential? {
    guard tab.profile.persistence == .persistent else { return nil }
    do { return try credentialStore.credential(for: prompt.space) } catch {
      tab.state.report(error)
      return nil
    }
  }

  /// Called when a sheet closes; shows the next queued prompt.
  func sheetDidEnd() {
    presentedPrompt = nil
    presentedSheet = nil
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

  /// Denies a prompt that cannot be shown and says why.
  func denyUnshowable(_ prompt: BrowserPrompt, tab: any BrowserTab, reason: String) {
    switch prompt {
    case .dialog(let dialog): dialog.cancel()
    case .permission(let permission): permission.deny()
    case .fileChooser(let chooser): chooser.cancel()
    case .download(let download): download.cancel()
    case .authentication(let auth): auth.cancel()
    case .certificateError(let certificate): certificate.cancel()
    case .color(let color): color.cancel()
    }
    tab.state.report(
      .featureUnsupported(feature: "\(prompt.kindName): \(reason)", engine: tab.engineKind))
  }
}

extension Logger {
  static let presenter = Logger(subsystem: "ai.omnigent.browser", category: "presenter")
}

#if os(macOS)
  /// Native sheets on macOS: NSAlert for dialogs, permissions and HTTP auth, NSOpenPanel and
  /// NSSavePanel for files and downloads, NSColorPanel for colors.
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
      case .color(let color): showColorPanel(color)
      case .certificateError: return false
      }
      return true
    }

    func dismissPresentedSheet() {
      if let alert = presentedAlert, let parent = alert.window.sheetParent {
        parent.endSheet(alert.window, returnCode: .cancel)
      } else if let panel = presentedPanel {
        panel.cancel(nil)
      } else if presentedSheet is ColorPanelObserver {
        NSColorPanel.shared.close()
      }
    }

    private func run(
      _ alert: NSAlert, in window: NSWindow, _ done: @escaping (NSApplication.ModalResponse) -> Void
    ) {
      presentedSheet = alert
      alert.beginSheetModal(for: window) { [weak self] response in
        MainActor.assumeIsolated {
          done(response)
          self?.sheetDidEnd()
        }
      }
    }

    private func showDialog(_ prompt: BrowserDialogPrompt, in window: NSWindow) {
      let copy = Self.dialogCopy(prompt)
      let alert = NSAlert()
      alert.messageText = copy.title
      alert.informativeText = copy.message
      alert.addButton(withTitle: copy.accept)
      if prompt.kind != .alert { alert.addButton(withTitle: "Cancel") }
      var field: NSTextField?
      if prompt.kind == .prompt {
        let input = NSTextField(string: prompt.defaultText)
        input.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
        input.identify("browser.dialog.text")
        alert.accessoryView = input
        alert.window.initialFirstResponder = input
        field = input
      }
      run(alert, in: window) { response in
        if response == .alertFirstButtonReturn {
          prompt.accept(text: field?.stringValue)
        } else {
          prompt.cancel()
        }
      }
    }

    private func showPermission(
      _ prompt: BrowserPermissionPrompt, tab: any BrowserTab, in window: NSWindow
    ) {
      let copy = Self.permissionCopy(prompt, persistent: tab.profile.persistence == .persistent)
      let alert = NSAlert()
      alert.messageText = copy.title
      alert.informativeText = copy.message
      alert.addButton(withTitle: "Allow")
      alert.addButton(withTitle: "Don't Allow")
      alert.showsSuppressionButton = true
      alert.suppressionButton?.title = "Remember for this site"
      alert.suppressionButton?.state = .on
      run(alert, in: window) { [weak self] response in
        guard !prompt.isFinished else { return }
        guard response == .alertFirstButtonReturn || response == .alertSecondButtonReturn else {
          prompt.dismiss()
          return
        }
        self?.recordPermission(
          prompt, allowed: response == .alertFirstButtonReturn,
          remember: alert.suppressionButton?.state == .on, tab: tab)
      }
    }

    private func showAuth(_ prompt: BrowserAuthPrompt, tab: any BrowserTab, in window: NSWindow) {
      let copy = Self.authCopy(prompt.space)
      let alert = NSAlert()
      alert.messageText = copy.title
      alert.informativeText = copy.message
      alert.addButton(withTitle: "Sign In")
      alert.addButton(withTitle: "Cancel")
      let stored = storedCredential(for: prompt, tab: tab)
      let username = NSTextField(string: stored?.username ?? "")
      username.placeholderString = "User name"
      username.identify("browser.auth.username")
      let password = NSSecureTextField(string: stored?.password ?? "")
      password.placeholderString = "Password"
      password.identify("browser.auth.password")
      let remember = NSButton(checkboxWithTitle: "Remember in Keychain", target: nil, action: nil)
      remember.state = stored == nil ? .off : .on
      remember.isHidden = tab.profile.persistence != .persistent
      let stack = NativeStack(.vertical, spacing: 6, views: [username, password, remember])
      stack.frame = CGRect(x: 0, y: 0, width: 300, height: 84)
      alert.accessoryView = stack
      alert.window.initialFirstResponder = username
      run(alert, in: window) { [weak self] response in
        guard response == .alertFirstButtonReturn else {
          prompt.cancel()
          return
        }
        let credential = BrowserCredential(
          username: username.stringValue, password: password.stringValue)
        if remember.state == .on, !remember.isHidden {
          self?.rememberCredential(credential, for: prompt, tab: tab)
        }
        prompt.respond(credential)
      }
    }

    private func showFileChooser(_ prompt: BrowserFileChooserPrompt, in window: NSWindow) {
      let types = Self.contentTypes(prompt)
      let panel: NSSavePanel
      if prompt.mode == .save {
        panel = NSSavePanel()
        panel.nameFieldStringValue = prompt.suggestedName
      } else {
        let open = NSOpenPanel()
        open.canChooseFiles = prompt.mode != .openFolder
        open.canChooseDirectories = prompt.mode == .openFolder
        open.allowsMultipleSelection = prompt.mode == .openMultiple
        panel = open
      }
      if !types.isEmpty { panel.allowedContentTypes = types }
      presentedSheet = panel
      panel.beginSheetModal(for: window) { [weak self] response in
        MainActor.assumeIsolated {
          let urls =
            response == .OK ? ((panel as? NSOpenPanel)?.urls ?? panel.url.map { [$0] } ?? []) : []
          if urls.isEmpty { prompt.cancel() } else { prompt.choose(urls) }
          self?.sheetDidEnd()
        }
      }
    }

    static func contentTypes(_ prompt: BrowserFileChooserPrompt) -> [UTType] {
      var types = prompt.allowedExtensions.compactMap { UTType(filenameExtension: $0) }
      for mime in prompt.allowedMIMETypes {
        if mime.hasSuffix("/*") {
          let family = String(mime.dropLast(2))
          types.append(
            family == "image"
              ? .image
              : family == "video"
                ? .movie
                : family == "audio" ? .audio : family == "text" ? .text : .item)
        } else if let type = UTType(mimeType: mime) {
          types.append(type)
        }
      }
      return types
    }

    private func showSavePanel(_ prompt: BrowserDownloadPrompt, in window: NSWindow) {
      let panel = NSSavePanel()
      panel.nameFieldStringValue = BrowserDownloadSettings.safeFileName(prompt.suggestedName)
      panel.directoryURL = downloadSettings.directory
      panel.message = "Save the download from \(Self.host(prompt.url))"
      presentedSheet = panel
      panel.beginSheetModal(for: window) { [weak self] response in
        MainActor.assumeIsolated {
          if response == .OK, let url = panel.url { prompt.save(to: url) } else { prompt.cancel() }
          self?.sheetDidEnd()
        }
      }
    }

    private func showColorPanel(_ prompt: BrowserColorPrompt) {
      let observer = ColorPanelObserver(prompt: prompt) { [weak self] in self?.sheetDidEnd() }
      presentedSheet = observer
      observer.show()
    }

    func openInWindow(_ popup: BrowserPopup) {
      BrowserPopupWindowController.open(popup, presenter: self)
    }
  }

  /// Answers a color prompt when the shared color panel closes.
  final class ColorPanelObserver: NSObject {
    let prompt: BrowserColorPrompt
    private let onEnd: () -> Void
    private var observer: (any NSObjectProtocol)?

    init(prompt: BrowserColorPrompt, onEnd: @escaping () -> Void) {
      self.prompt = prompt
      self.onEnd = onEnd
    }

    func show() {
      let panel = NSColorPanel.shared
      panel.color = Self.color(hex: prompt.initialColor) ?? .black
      panel.showsAlpha = false
      observer = NotificationCenter.default.addObserver(
        forName: NSWindow.willCloseNotification, object: panel, queue: .main
      ) { [weak self] _ in MainActor.assumeIsolated { self?.finish() } }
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
      let parts = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map {
        String(format: "%02x", Int(($0 * 255).rounded()))
      }
      return "#" + parts.joined()
    }

    static func color(hex: String) -> NSColor? {
      guard hex.count == 7, hex.first == "#", let value = Int(hex.dropFirst(), radix: 16) else {
        return nil
      }
      return NSColor(
        srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
        blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }
  }

  /// A window for a popup when the app has no tab strip handler (`BrowserPromptPresenter.onOpenPopup`).
  final class BrowserPopupWindowController: NSWindowController, NSWindowDelegate {
    private static var open: [BrowserPopupWindowController] = []
    private let tab: any BrowserTab

    static func open(_ popup: BrowserPopup, presenter: BrowserPromptPresenter) {
      let controller = BrowserPopupWindowController(popup: popup, presenter: presenter)
      open.append(controller)
      controller.showWindow(nil)
    }

    private init(popup: BrowserPopup, presenter: BrowserPromptPresenter) {
      tab = popup.tab
      let size = popup.requestedSize ?? CGSize(width: 900, height: 700)
      let window = NSWindow(
        contentRect: NSRect(origin: .zero, size: size),
        styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered,
        defer: false)
      window.title = popup.targetURL?.host(percentEncoded: false) ?? "New Window"
      window.isReleasedWhenClosed = false
      let preferences = BrowserPreferences(
        defaultEngine: popup.tab.engineKind, allowedEngines: [popup.tab.engineKind])
      let controller = BrowserController(
        adopting: popup.tab, preferences: preferences, provider: PopupProvider(tab: popup.tab),
        presenter: presenter)
      window.contentMinSize = CGSize(width: 320, height: 240)
      window.contentView = BrowserView(
        controller: controller, showsToolbar: !popup.disposition.wantsWindow)
      window.center()
      super.init(window: window)
      window.delegate = self
      observeClose()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func observeClose() {
      withObservationTracking {
        _ = tab.state.isClosed
      } onChange: { [weak self] in
        Task { @MainActor in self?.window?.close() }
      }
    }

    func windowWillClose(_ notification: Notification) {
      tab.close()
      Self.open.removeAll { $0 === self }
    }
  }

  /// A provider that only knows the popup's engine; the window never switches engines.
  final class PopupProvider: BrowserEngineProvider {
    private let tab: any BrowserTab

    init(tab: any BrowserTab) { self.tab = tab }

    var offeredEngines: [BrowserEngineKind] { [tab.engineKind] }

    func availability(of kind: BrowserEngineKind) -> BrowserEngineAvailability {
      kind == tab.engineKind
        ? .available
        : .unavailable(.engineNotBundled(kind, reason: "Popup windows keep their engine."))
    }

    func engine(for kind: BrowserEngineKind) throws(BrowserError) -> any BrowserEngine {
      throw .engineNotBundled(kind, reason: "Popup windows keep their engine.")
    }
  }
#else
  /// iOS and iPadOS sheets: UIAlertController for dialogs, permissions and HTTP auth.
  extension BrowserPromptPresenter {
    func showSheet(_ prompt: BrowserPrompt, for tab: any BrowserTab) -> Bool {
      guard
        let root = tab.platformView.containingController ?? tab.platformView.window?.rootViewController
      else {
        denyUnshowable(prompt, tab: tab, reason: "the tab is not in a window")
        return false
      }
      let host = root.presentedViewController ?? root
      let alert: UIAlertController
      switch prompt {
      case .dialog(let dialog): alert = dialogAlert(dialog)
      case .permission(let permission): alert = permissionAlert(permission, tab: tab)
      case .authentication(let auth): alert = authAlert(auth, tab: tab)
      case .download(let download):
        download.save(to: downloadSettings.uniqueDestination(for: download.suggestedName))
        return false
      case .fileChooser, .color, .certificateError:
        denyUnshowable(prompt, tab: tab, reason: "not supported on this platform")
        return false
      }
      presentedSheet = alert
      host.present(alert, animated: true)
      return true
    }

    func dismissPresentedSheet() {
      (presentedSheet as? UIAlertController)?.dismiss(animated: true) { [weak self] in
        MainActor.assumeIsolated { self?.sheetDidEnd() }
      }
    }

    func openInWindow(_ popup: BrowserPopup) {
      if let url = popup.targetURL { popup.opener.load(url) }
      popup.tab.close()
    }

    private func action(_ title: String, _ style: UIAlertAction.Style, _ run: @escaping () -> Void)
      -> UIAlertAction
    {
      UIAlertAction(title: title, style: style) { [weak self] _ in
        MainActor.assumeIsolated {
          run()
          self?.sheetDidEnd()
        }
      }
    }

    private func dialogAlert(_ prompt: BrowserDialogPrompt) -> UIAlertController {
      let copy = Self.dialogCopy(prompt)
      let alert = UIAlertController(
        title: copy.title, message: copy.message, preferredStyle: .alert)
      if prompt.kind == .prompt {
        alert.addTextField {
          $0.text = prompt.defaultText
          $0.identify("browser.dialog.text")
        }
      }
      alert.addAction(
        action(copy.accept, .default) { [weak alert] in
          prompt.accept(text: alert?.textFields?.first?.text)
        })
      if prompt.kind != .alert {
        alert.addAction(action("Cancel", .cancel) { prompt.cancel() })
      }
      return alert
    }

    private func permissionAlert(_ prompt: BrowserPermissionPrompt, tab: any BrowserTab)
      -> UIAlertController
    {
      let copy = Self.permissionCopy(prompt, persistent: tab.profile.persistence == .persistent)
      let alert = UIAlertController(
        title: copy.title, message: copy.message, preferredStyle: .alert)
      alert.addAction(
        action("Allow", .default) { [weak self] in
          self?.recordPermission(prompt, allowed: true, remember: true, tab: tab)
        })
      alert.addAction(
        action("Don't Allow", .cancel) { [weak self] in
          self?.recordPermission(prompt, allowed: false, remember: true, tab: tab)
        })
      return alert
    }

    private func authAlert(_ prompt: BrowserAuthPrompt, tab: any BrowserTab) -> UIAlertController {
      let copy = Self.authCopy(prompt.space)
      let stored = storedCredential(for: prompt, tab: tab)
      let alert = UIAlertController(
        title: copy.title, message: copy.message, preferredStyle: .alert)
      alert.addTextField {
        $0.placeholder = "User name"
        $0.text = stored?.username
        $0.identify("browser.auth.username")
      }
      alert.addTextField {
        $0.placeholder = "Password"
        $0.text = stored?.password
        $0.isSecureTextEntry = true
        $0.identify("browser.auth.password")
      }
      alert.addAction(
        action("Sign In", .default) { [weak alert] in
          prompt.respond(
            BrowserCredential(
              username: alert?.textFields?.first?.text ?? "",
              password: alert?.textFields?.last?.text ?? ""))
        })
      alert.addAction(action("Cancel", .cancel) { prompt.cancel() })
      return alert
    }
  }
#endif
