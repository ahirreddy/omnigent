public import AppKit
public import Foundation
internal import OWLProtocol
public import Observation
internal import os

/// Receives browser UI requested by a page (protocol 1.1); without one, requests are denied.
public protocol WebViewUIDelegate: AnyObject {
  func webView(_ webView: WebView, didRequest prompt: WebPrompt)
  func webView(_ webView: WebView, didCancel prompt: WebPrompt, reason: String)
  func webView(_ webView: WebView, didOpen popup: WebPopup)
  func webView(_ webView: WebView, didBlock popup: WebBlockedPopup)
  func webView(_ webView: WebView, wantsToOpenExternally request: WebExternalURLRequest)
}
extension WebViewUIDelegate {
  /// Reports the request as blocked.
  public func webView(_ webView: WebView, wantsToOpenExternally request: WebExternalURLRequest) { webView.reportUnhandledExternalURL(request) }
}
/// A page request that needs an answer.
public enum WebPrompt: Identifiable {
  case dialog(WebDialogRequest)
  case permission(WebPermissionRequest)
  case fileChooser(WebFileChooserRequest)
  case download(WebDownloadRequest)
  case authentication(WebAuthRequest)
  case certificateError(WebCertificateErrorRequest)
  case contextMenu(WebContextMenu)
  case color(WebColorRequest)
  /// The underlying request.
  public var request: WebPromptRequest {
    switch self {
    case .dialog(let req): req
    case .permission(let req): req
    case .fileChooser(let req): req
    case .download(let req): req
    case .authentication(let req): req
    case .certificateError(let req): req
    case .contextMenu(let req): req
    case .color(let req): req
    }
  }
  /// The host's prompt ID, unique within the view.
  public var id: UInt64 { request.id }
}
/// What every prompt shares: identity, the view that asked, and whether it is finished.
public class WebPromptRequest {
  /// Host-assigned ID, unique within the view.
  public let id: UInt64
  /// The view that asked.
  public private(set) weak var webView: WebView?
  /// Whether the prompt was answered or withdrawn.
  public private(set) var isFinished = false
  /// Why the host withdrew the prompt, if it did.
  public private(set) var cancellationReason: String?
  init(id: UInt64, webView: WebView) { (self.id, self.webView) = (id, webView) }
  func reply(_ kind: OWLMessageKind, _ fields: WireEncoder = WireEncoder()) {
    guard let webView else { return }
    guard !isFinished else {
      Logger.view.error("Prompt \(self.id) was answered after it finished.")
      webView.lastError = .promptFinished("prompt \(id)")
      webView.changed()
      return
    }
    isFinished = true
    webView.send(kind, fields.u64(.promptID, id))
    webView.promptFinished(self)
  }
  func replyAccepted(_ kind: OWLMessageKind, _ accepted: Bool, _ configure: (WireEncoder) -> WireEncoder = { $0 }) { reply(kind, configure(WireEncoder().bool(.accepted, accepted))) }
  func failInvalidArgument(_ message: String, cancel: () -> Void) {
    webView?.lastError = .invalidArgument(message)
    webView?.changed()
    cancel()
  }
  func finishLocally() {
    guard !isFinished else { return }
    isFinished = true
    webView?.promptFinished(self)
  }
  func withdraw(reason: String) { (cancellationReason, isFinished) = (reason, true) }
}
/// Which JavaScript dialog the page opened.
nonisolated public enum WebDialogKind: Sendable, Hashable {
  case alert, confirm, prompt, beforeUnload
  private static let wireMap: [OWLDialogKind: Self] = [.confirm: .confirm, .prompt: .prompt, .beforeUnload: .beforeUnload]
  init(wire value: UInt64) { self = OWLDialogKind(rawValue: value).flatMap { Self.wireMap[$0] } ?? .alert }
}
/// A JavaScript dialog. The page is paused until it is answered.
public final class WebDialogRequest: WebPromptRequest {
  /// The dialog type.
  public let kind: WebDialogKind
  /// The page origin that opened it.
  public let origin: URL?
  /// The message.
  public let message: String
  /// `prompt()` only: the initial text.
  public let defaultText: String
  /// `beforeunload` only: whether the page is reloading rather than leaving.
  public let isReload: Bool
  init(id: UInt64, webView: WebView, fields: WireDecoder) {
    (kind, origin, message, defaultText, isReload) = (
      WebDialogKind(wire: fields.u64(.dialogKind) ?? 0), fields.url(.origin), fields.string(.message) ?? "", fields.string(.defaultText) ?? "", fields.bool(.isReload))
    super.init(id: id, webView: webView)
  }
  /// Answers OK (alert, confirm, leave) or with `text` (prompt).
  public func accept(text: String? = nil) { replyAccepted(.dialogReply, true) { enc in text.map { enc.string(.text, $0) } ?? enc } }
  /// Answers Cancel (confirm and prompt return false and null; beforeunload stays).
  public func cancel() { replyAccepted(.dialogReply, false) }
}
/// Permissions a page can ask for.
nonisolated public struct WebPermissions: OptionSet, Sendable, Hashable {
  /// Raw bits (the OWLPermission values).
  public let rawValue: UInt64
  /// Creates permissions from raw bits.
  public init(rawValue: UInt64) { self.rawValue = rawValue }
  /// Camera capture.
  public static let camera = Self(rawValue: OWLPermission.camera.rawValue)
  /// Microphone capture.
  public static let microphone = Self(rawValue: OWLPermission.microphone.rawValue)
  /// Location.
  public static let geolocation = Self(rawValue: OWLPermission.geolocation.rawValue)
  /// Web notifications.
  public static let notifications = Self(rawValue: OWLPermission.notifications.rawValue)
  /// Clipboard read.
  public static let clipboard = Self(rawValue: OWLPermission.clipboard.rawValue)
  /// Screen or tab capture.
  public static let screenCapture = Self(rawValue: OWLPermission.screenCapture.rawValue)
  /// MIDI system exclusive messages.
  public static let midi = Self(rawValue: OWLPermission.MIDI.rawValue)
  /// Requests to loopback or private-network addresses (protocol 1.3; older hosts report `other`).
  public static let localNetwork = Self(rawValue: OWLPermission.localNetwork.rawValue)
  /// A request type with no case of its own. Deny it.
  public static let other = Self(rawValue: OWLPermission.other.rawValue)
}
/// A permission request. The decision applies to every permission in it.
public final class WebPermissionRequest: WebPromptRequest {
  /// The requesting origin.
  public let origin: URL?
  /// What the page asked for.
  public let permissions: WebPermissions
  init(id: UInt64, webView: WebView, fields: WireDecoder) {
    (origin, permissions) = (fields.url(.origin), WebPermissions(rawValue: fields.u64(.permissions) ?? 0))
    super.init(id: id, webView: webView)
  }
  /// Grants the request.
  public func allow() { decide(.allow) }
  /// Denies the request.
  public func deny() { decide(.deny) }
  /// Closes the prompt without a decision; the page may ask again.
  public func dismiss() { decide(.dismiss) }
  private func decide(_ result: OWLPermissionResult) { reply(.permissionReply, WireEncoder().u64(.permissionResult, result.rawValue).u64(.permissions, result == .allow ? permissions.rawValue : 0)) }
}
/// HTTP or proxy authentication.
public final class WebAuthRequest: WebPromptRequest {
  /// The origin that triggered it.
  public let origin: URL?
  /// The server or proxy host.
  public let host: String
  /// The port.
  public let port: Int
  /// The realm, possibly empty.
  public let realm: String
  /// The scheme, for example "basic" or "digest".
  public let scheme: String
  /// Whether a proxy asked.
  public let isProxy: Bool
  init(id: UInt64, webView: WebView, fields: WireDecoder) {
    (origin, host, port, realm, scheme, isProxy) = (
      fields.url(.origin), fields.string(.host) ?? "", Int(clamping: fields.u64(.port) ?? 0),
      fields.string(.realm) ?? "", fields.string(.scheme) ?? "", fields.bool(.isProxy))
    super.init(id: id, webView: webView)
  }
  /// Answers with credentials. They cross to the host once and are not stored by the web layer.
  public func respond(username: String, password: String) { replyAccepted(.authReply, true) { $0.string(.username, username).string(.password, password) } }
  /// Cancels; the load fails with an authentication error.
  public func cancel() { replyAccepted(.authReply, false) }
}
/// A certificate error on a load. Show an interstitial; proceed only when allowed.
public final class WebCertificateErrorRequest: WebPromptRequest {
  /// The URL that failed.
  public let url: URL?
  /// Chromium's net error code, for example -202 (authority invalid).
  public let errorCode: Int
  /// What is wrong, in plain words.
  public let message: String
  /// The certificate subject.
  public let subject: String
  /// The certificate issuer.
  public let issuer: String
  /// The certificate validity.
  public let validFrom: Date?
  /// The certificate expiry.
  public let validUntil: Date?
  /// Whether Chromium lets the user proceed (false for HSTS hosts, for example).
  public let isOverridable: Bool
  init(id: UInt64, webView: WebView, fields: WireDecoder) {
    let date: (OWLField) -> Date? = { fields.double($0).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil } }
    (url, errorCode, message, subject, issuer, validFrom, validUntil, isOverridable) = (
      fields.url(.URL), Int(fields.i64(.errorCode) ?? 0), fields.string(.message) ?? "", fields.string(.certSubject) ?? "",
      fields.string(.certIssuer) ?? "", date(.certValidStart), date(.certValidExpiry), fields.bool(.overridable))
    super.init(id: id, webView: webView)
  }
  /// Proceeds despite the error; non-overridable errors stay blocked and report `invalidArgument`.
  public func proceed() {
    if isOverridable { replyAccepted(.certificateReply, true) }
    else { failInvalidArgument("This certificate error cannot be overridden.", cancel: cancel) }
  }
  /// Stops the load; the page shows Chromium's error.
  public func cancel() { if isOverridable { replyAccepted(.certificateReply, false) } else { finishLocally() } }
}
/// `<input type=color>`. The host blocks Chromium's own color panel and asks here instead.
public final class WebColorRequest: WebPromptRequest {
  /// The input's current value, "#rrggbb".
  public let initialColor: String
  init(id: UInt64, webView: WebView, fields: WireDecoder) {
    initialColor = fields.string(.color) ?? "#000000"
    super.init(id: id, webView: webView)
  }
  /// Sets the input to `hex` ("#rrggbb") and fires input and change events.
  public func choose(_ hex: String) {
    if hex.count == 7, hex.first == "#", hex.dropFirst().allSatisfy({ $0.isASCII && $0.isHexDigit }) { replyAccepted(.colorReply, true) { $0.string(.color, hex) } }
    else { failInvalidArgument("A color must be #rrggbb, not \(hex).", cancel: cancel) }
  }
  /// Leaves the input unchanged.
  public func cancel() { replyAccepted(.colorReply, false) }
}
/// What a file chooser lets the user pick.
nonisolated public enum WebFileChooserMode: Sendable, Hashable {
  case open, openMultiple, openFolder, save
  private static let wireMap: [OWLFileChooserMode: Self] = [.openMultiple: .openMultiple, .openFolder: .openFolder, .save: .save]
  init(wire value: UInt64) { self = OWLFileChooserMode(rawValue: value).flatMap { Self.wireMap[$0] } ?? .open }
}
/// One entry of an `accept` attribute.
nonisolated public struct WebFileType: Sendable, Hashable, Decodable {
  /// The MIME type or extension the page wrote, for example "image/*" or ".png".
  public let filter: String
  /// Extensions without the dot, for example ["png", "jpg"].
  public let extensions: [String]
  /// A description, possibly empty.
  public let description: String
}
/// `<input type=file>` or a File System Access picker.
public final class WebFileChooserRequest: WebPromptRequest {
  /// What may be picked.
  public let mode: WebFileChooserMode
  /// The panel title, possibly empty.
  public let title: String
  /// A suggested path or file name, possibly empty.
  public let defaultPath: String
  /// Allowed types; empty allows everything.
  public let acceptTypes: [WebFileType]
  init(id: UInt64, webView: WebView, fields: WireDecoder) throws(WebLayerError) {
    (mode, title, defaultPath) = (WebFileChooserMode(wire: fields.u64(.fileChooserMode) ?? 0), fields.string(.title) ?? "", fields.string(.defaultText) ?? "")
    acceptTypes = try WireJSON.decode([WebFileType].self, fields.string(.acceptTypes) ?? "[]", field: "AcceptTypes")
    super.init(id: id, webView: webView)
  }
  /// Answers with the chosen files. Each must be a file URL.
  public func choose(_ urls: [URL]) {
    if urls.allSatisfy(\.isFileURL), !urls.isEmpty { replyAccepted(.fileChooserReply, true) { $0.string(.paths, WireJSON.encode(urls.map(\.path))) } }
    else { failInvalidArgument("A file chooser answer needs at least one file URL.", cancel: cancel) }
  }
  /// Cancels; the input keeps its previous files.
  public func cancel() { replyAccepted(.fileChooserReply, false) }
}
/// A download the page started. Choose where it goes, or cancel it.
public final class WebDownloadRequest: WebPromptRequest {
  /// Chromium's ID for the download.
  public let downloadID: UInt32
  /// What is downloaded.
  public let url: URL?
  /// The file name the server or page suggested.
  public let suggestedName: String
  /// The MIME type, possibly empty.
  public let mimeType: String
  /// The size, when known.
  public let totalBytes: Int64?
  init(id: UInt64, webView: WebView, fields: WireDecoder) {
    (downloadID, url, suggestedName, mimeType, totalBytes) = (
      UInt32(truncatingIfNeeded: fields.u64(.downloadID) ?? 0), fields.url(.URL), fields.string(.suggestedName) ?? "",
      fields.string(.mimeType) ?? "", fields.i64(.totalBytes).flatMap { $0 >= 0 ? $0 : nil })
    super.init(id: id, webView: webView)
  }
  /// Starts the download into `destination` (a file URL) and adds it to `Session.downloads`.
  @discardableResult public func save(to destination: URL) -> WebDownload? {
    guard destination.isFileURL, let webView else {
      failInvalidArgument("A download destination must be a file URL.", cancel: cancel)
      return nil
    }
    let download = webView.session.downloads.started(by: self, viewID: webView.id, to: destination)
    replyAccepted(.downloadReply, true) { $0.string(.path, destination.path) }
    return download
  }
  /// Cancels before anything is written.
  public func cancel() { replyAccepted(.downloadReply, false) }
}
/// Where a download stands.
nonisolated public enum WebDownloadState: Sendable, Hashable {
  case inProgress, paused, complete, cancelled, interrupted
  private static let wireMap: [OWLDownloadState: Self] = [.complete: .complete, .cancelled: .cancelled, .interrupted: .interrupted, .paused: .paused]
  init(wire value: UInt64) { self = OWLDownloadState(rawValue: value).flatMap { Self.wireMap[$0] } ?? .inProgress }
  /// Whether the download stopped for good.
  public var isFinal: Bool { self == .complete || self == .cancelled || self == .interrupted }
}
/// One download, updated as the host reports progress.
@Observable public final class WebDownload: Identifiable {
  /// Chromium's ID for the download.
  public let id: UInt32
  /// What is downloaded.
  public let url: URL?
  /// The suggested file name.
  public let suggestedName: String
  /// Where the file goes.
  public let destination: URL
  /// Bytes received so far.
  public internal(set) var receivedBytes: Int64 = 0
  /// The size, when known.
  public internal(set) var totalBytes: Int64?
  /// Progress state.
  public internal(set) var state = WebDownloadState.inProgress
  @ObservationIgnored weak var session: Session?
  @ObservationIgnored let viewID: UInt64
  init(request: WebDownloadRequest, viewID: UInt64, destination: URL, session: Session) {
    (id, url, suggestedName, self.destination, self.viewID, self.session, totalBytes) = (
      request.downloadID, request.url, request.suggestedName, destination, viewID, session, request.totalBytes)
  }
  /// Progress in `0...1`, when the size is known.
  public var fractionCompleted: Double? {
    guard let totalBytes, totalBytes > 0 else { return state == .complete ? 1 : nil }
    return min(max(Double(receivedBytes) / Double(totalBytes), 0), 1)
  }
  /// Cancels the download.
  public func cancel() throws(WebLayerError) { try control(.cancel) }
  /// Pauses the download.
  public func pause() throws(WebLayerError) { try control(.pause) }
  /// Resumes a paused download.
  public func resume() throws(WebLayerError) { try control(.resume) }
  private func control(_ command: OWLDownloadCommand) throws(WebLayerError) {
    guard !state.isFinal else { throw .promptFinished("download \(id) already stopped") }
    guard let session else { throw .notReady }
    try session.post(.downloadControl, target: viewID, WireEncoder().u64(.downloadID, UInt64(id)).u64(.downloadCommand, command.rawValue))
  }
}
/// Every download in a session, newest first.
@Observable public final class WebDownloadList {
  /// The downloads.
  public private(set) var items: [WebDownload] = []
  /// Called when a download is added or changes state.
  @ObservationIgnored public var onChange: ((WebDownload) -> Void)?
  @ObservationIgnored weak var session: Session?
  init() {}
  func started(by request: WebDownloadRequest, viewID: UInt64, to destination: URL) -> WebDownload? {
    guard let session else { return nil }
    let download = WebDownload(request: request, viewID: viewID, destination: destination, session: session)
    items.insert(download, at: 0)
    onChange?(download)
    return download
  }
  func update(_ fields: WireDecoder) {
    guard let raw = fields.u64(.downloadID) else {
      Logger.session.error("DownloadUpdated without a DownloadID.")
      return
    }
    guard let download = items.first(where: { $0.id == UInt32(truncatingIfNeeded: raw) }) else {
      Logger.session.debug("Progress for download \(raw) before it was accepted.")
      return
    }
    (download.receivedBytes, download.totalBytes, download.state) = (
      fields.i64(.receivedBytes) ?? download.receivedBytes, fields.i64(.totalBytes).flatMap { $0 >= 0 ? $0 : nil }, WebDownloadState(wire: fields.u64(.downloadState) ?? 0))
    onChange?(download)
  }
  /// Removes finished downloads from the list. Files stay on disk.
  public func clearFinished() { items.removeAll { $0.state.isFinal } }
}
nonisolated enum WireJSON {
  static func decode<T: Decodable>(_ type: T.Type, _ json: String, field: String) throws(WebLayerError) -> T {
    do { return try JSONDecoder().decode(type, from: Data(json.utf8)) } catch { throw .channelFailed("Field \(field) is not valid JSON: \(error.localizedDescription)") }
  }
  static func encode<T: Encodable>(_ value: T) -> String {
    let result = Result { () throws(WebLayerError) in try encoded(value) }
    guard case .success(let text) = result else { preconditionFailure("\(T.self): \(result)") }
    return text
  }
  static func encoded<T: Encodable>(_ value: T) throws(WebLayerError) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    let data: Data
    do { data = try encoder.encode(value) } catch { throw .invalidArgument("JSON encoding of \(T.self) failed: \(error.localizedDescription)") }
    guard let text = String(bytes: data, encoding: .utf8) else { throw .invalidArgument("JSONEncoder produced invalid UTF-8.") }
    return text
  }
}
/// One item of the host's context menu model.
nonisolated public struct WebMenuItem: Sendable, Hashable, Decodable {
  /// What the item is.
  public enum Kind: String, Sendable, Hashable, Decodable { case command, check, radio, separator, submenu }
  /// Chromium's command ID; send it back to run the command.
  public let id: Int
  /// The item kind.
  public let kind: Kind
  /// The label, without mnemonics.
  public let label: String
  /// Whether the command is enabled.
  public let enabled: Bool
  /// Whether a check or radio item is on.
  public let checked: Bool
  /// Submenu items; empty for other kinds.
  public let items: [Self]
  private enum CodingKeys: String, CodingKey { case id, kind, label, enabled, checked, items }
  /// Decodes one MenuItems entry; `items` is present only for submenus.
  public init(from decoder: any Decoder) throws {
    let box = try decoder.container(keyedBy: CodingKeys.self)
    (id, kind, label, enabled, checked, items) = (
      try box.decode(Int.self, forKey: .id), try box.decode(Kind.self, forKey: .kind), try box.decode(String.self, forKey: .label),
      try box.decode(Bool.self, forKey: .enabled), try box.decode(Bool.self, forKey: .checked), try box.decodeIfPresent([Self].self, forKey: .items) ?? [])
  }
}
/// What was under the pointer when the menu opened.
nonisolated public struct WebMenuContext: Sendable, Hashable, Decodable {
  /// The link, if the menu opened on one.
  public let linkURL: String
  /// The image or media source, if any.
  public let sourceURL: String
  /// The page URL.
  public let pageURL: String
  /// The frame URL.
  public let frameURL: String
  /// The selected text.
  public let selectionText: String
  /// Whether the target is editable.
  public let isEditable: Bool
}
/// A context menu opened by the page; agent clicks never open one.
public final class WebContextMenu: WebPromptRequest {
  /// Where the menu opened, in view points (top-left origin).
  public let location: CGPoint
  /// The host's items.
  public let items: [WebMenuItem]
  /// The context the menu opened in.
  public let context: WebMenuContext
  init(id: UInt64, webView: WebView, fields: WireDecoder) throws(WebLayerError) {
    location = CGPoint(x: fields.double(.X) ?? 0, y: fields.double(.Y) ?? 0)
    items = try WireJSON.decode([WebMenuItem].self, fields.string(.menuItems) ?? "[]", field: "MenuItems")
    context = try WireJSON.decode(WebMenuContext.self, fields.string(.menuParams) ?? "{}", field: "MenuParams")
    super.init(id: id, webView: webView)
  }
  /// Runs one of the host's commands.
  public func select(commandID: Int) { reply(.contextMenuReply, WireEncoder().i64(.commandID, Int64(commandID))) }
  /// Closes the menu without running a host command (also after running an app item).
  public func dismiss() { reply(.contextMenuReply, WireEncoder().i64(.commandID, -1)) }
}
/// An item the app adds to a page's context menu.
public struct WebAppMenuItem {
  /// The label.
  public let title: String
  /// Runs when chosen.
  public let action: () -> Void
  /// Creates an item.
  public init(title: String, action: @escaping () -> Void) { (self.title, self.action) = (title, action) }
}
/// Shows a `WebContextMenu` as a native `NSMenu` and answers it with the chosen command.
public enum WebContextMenuPresenter {
  /// Pops the menu up at its location in `view` with optional `appItems` above the host's items.
  public static func present(_ menu: WebContextMenu, in view: NSView, appItems: [WebAppMenuItem] = []) {
    let target = MenuTarget(menu: menu, appItems: appItems)
    let point = view.isFlipped ? menu.location : NSPoint(x: menu.location.x, y: view.bounds.height - menu.location.y)
    target.finish(menuOpened: makeMenu(menu, appItems: appItems, target: target).popUp(positioning: nil, at: point, in: view))
  }
  static func makeMenu(_ menu: WebContextMenu, appItems: [WebAppMenuItem], target: MenuTarget) -> NSMenu {
    let nsMenu = NSMenu(title: "")
    nsMenu.autoenablesItems = false
    for (idx, item) in appItems.enumerated() {
      let menuItem = NSMenuItem(title: item.title, action: #selector(MenuTarget.runAppItem(_:)), keyEquivalent: "")
      (menuItem.tag, menuItem.target) = (idx, target)
      nsMenu.addItem(menuItem)
    }
    if !appItems.isEmpty, !menu.items.isEmpty { nsMenu.addItem(.separator()) }
    add(menu.items, to: nsMenu, target: target)
    return nsMenu
  }
  static func add(_ items: [WebMenuItem], to menu: NSMenu, target: AnyObject) {
    for item in items {
      switch item.kind {
      case .separator: menu.addItem(.separator())
      case .submenu:
        let (parent, submenu) = (NSMenuItem(title: item.label, action: nil, keyEquivalent: ""), NSMenu(title: item.label))
        submenu.autoenablesItems = false
        add(item.items, to: submenu, target: target)
        (parent.submenu, parent.isEnabled) = (submenu, item.enabled)
        menu.addItem(parent)
      case .command, .check, .radio:
        let menuItem = NSMenuItem(title: item.label, action: #selector(MenuTarget.runHostItem(_:)), keyEquivalent: "")
        (menuItem.tag, menuItem.target, menuItem.isEnabled, menuItem.state) = (item.id, target, item.enabled, item.checked ? .on : .off)
        menu.addItem(menuItem)
      }
    }
  }
}
final class MenuTarget: NSObject {
  let menu: WebContextMenu
  let appItems: [WebAppMenuItem]
  var chosenHostCommand: Int?
  var chosenAppItem: Int?
  init(menu: WebContextMenu, appItems: [WebAppMenuItem]) { (self.menu, self.appItems) = (menu, appItems) }
  @objc func runHostItem(_ sender: NSMenuItem) { chosenHostCommand = sender.tag }
  @objc func runAppItem(_ sender: NSMenuItem) { chosenAppItem = sender.tag }
  func finish(menuOpened: Bool) {
    if !menuOpened { Logger.view.error("The context menu could not be shown.") }
    if let command = chosenHostCommand {
      menu.select(commandID: command)
      return
    }
    menu.dismiss()
    if let idx = chosenAppItem, appItems.indices.contains(idx) { appItems[idx].action() }
  }
}
/// Where a page asked a new browsing context to open.
nonisolated public enum WebPopupDisposition: Sendable, Hashable {
  case currentTab, foregroundTab, backgroundTab, popup, window
  private static let wireMap: [OWLDisposition: Self] = [.currentTab: .currentTab, .backgroundTab: .backgroundTab, .popup: .popup, .window: .window]
  init(wire value: UInt64) { self = OWLDisposition(rawValue: value).flatMap { Self.wireMap[$0] } ?? .foregroundTab }
}
/// Which page-opened windows are allowed. The host applies it synchronously.
nonisolated public enum WebPopupPolicy: Sendable, Hashable {
  case allow, requireUserGesture, block
  var wire: OWLPopupPolicy { self == .allow ? .allow : (self == .block ? .block : .requireGesture) }
}
/// A view opened by the page, sharing the opener's profile.
public struct WebPopup {
  /// The new view. It is live, or about to be; embed it or close it.
  public let webView: WebView
  /// The view that opened it.
  public let opener: WebView
  /// The URL it is loading.
  public let targetURL: URL?
  /// Where the page wanted it.
  public let disposition: WebPopupDisposition
  /// Whether a user gesture opened it.
  public let userGesture: Bool
  /// The `window.open` target name, possibly empty.
  public let frameName: String
  /// The size window.open asked for, in points, when it asked.
  public let requestedSize: CGSize?
}
/// A window the popup policy stopped.
nonisolated public struct WebBlockedPopup: Sendable, Hashable {
  /// The URL the page tried to open.
  public let url: URL?
  /// Where the page wanted it.
  public let disposition: WebPopupDisposition
  /// Whether it followed a user gesture.
  public let userGesture: Bool
  /// Why it was blocked.
  public let reason: String
}
/// Declarative navigation rules enforced by the host for every navigation.
nonisolated public struct WebNavigationRules: Sendable, Hashable, Codable {
  /// Allowed schemes, lowercase; empty allows all.
  public var schemes: [String]
  /// Allowed host patterns (matching host and subdomains); empty allows all.
  public var allow: [String]
  /// Host patterns that are always blocked. Deny wins over allow.
  public var deny: [String]
  /// Blocks IP literals outside public unicast space (cloud metadata, RFC 1918, link-local).
  public var blockPrivateAddresses: Bool
  /// Allows loopback hosts even when private addresses are blocked or an allow list is set.
  public var allowLoopback: Bool
  /// Creates rules.
  public init(schemes: [String] = ["http", "https"], allow: [String] = [], deny: [String] = [], blockPrivateAddresses: Bool = true, allowLoopback: Bool = false) {
    (self.schemes, self.allow, self.deny, self.blockPrivateAddresses, self.allowLoopback) = (schemes, allow, deny, blockPrivateAddresses, allowLoopback)
  }
  var json: String { WireJSON.encode(self) }
}
