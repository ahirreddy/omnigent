public import AppKit
public import Foundation
internal import OWLProtocol
public import Observation
internal import os

/// Receives the browser UI a page asks for (protocol 1.1). See DESIGN.md, "Browser UI over the
/// channel".
///
/// Without a delegate every prompt is denied, popups are closed, and each is reported as
/// `WebViewEvent.featureBlocked`, as in protocol 1.0.
public protocol WebViewUIDelegate: AnyObject {
  /// The page needs an answer. Answer the prompt now or later; it stays in
  /// `WebView.pendingPrompts` until then.
  func webView(_ webView: WebView, didRequest prompt: WebPrompt)
  /// The host withdrew a prompt (navigation, view closed). Dismiss its UI.
  func webView(_ webView: WebView, didCancel prompt: WebPrompt, reason: String)
  /// The page opened a new view with an opener. Embed it, or close it.
  func webView(_ webView: WebView, didOpen popup: WebPopup)
  /// The popup policy stopped a new window.
  func webView(_ webView: WebView, didBlock popup: WebBlockedPopup)
  /// The page navigated to a scheme Chromium does not handle, such as Okta Verify's
  /// `com-okta-authenticator:` (protocol 1.3). Ask the user before opening it with the OS. The
  /// default reports it as `WebViewEvent.featureBlocked`.
  func webView(_ webView: WebView, wantsToOpenExternally request: WebExternalURLRequest)
}

extension WebViewUIDelegate {
  /// Reports the request as blocked.
  public func webView(_ webView: WebView, wantsToOpenExternally request: WebExternalURLRequest) {
    webView.reportUnhandledExternalURL(request)
  }
}

/// A page request that needs an answer.
public enum WebPrompt: Identifiable {
  /// `alert`, `confirm`, `prompt` or `beforeunload`.
  case dialog(WebDialogRequest)
  /// Camera, microphone, geolocation, notifications, clipboard and similar.
  case permission(WebPermissionRequest)
  /// `<input type=file>` and the File System Access pickers.
  case fileChooser(WebFileChooserRequest)
  /// Where to save a download, or whether to download at all.
  case download(WebDownloadRequest)
  /// HTTP or proxy authentication.
  case authentication(WebAuthRequest)
  /// A certificate error on a main-frame load.
  case certificateError(WebCertificateErrorRequest)
  /// A context menu, built from the host's menu model.
  case contextMenu(WebContextMenu)
  /// `<input type=color>`.
  case color(WebColorRequest)

  /// The underlying request.
  public var request: WebPromptRequest {
    switch self {
    case .dialog(let request): request
    case .permission(let request): request
    case .fileChooser(let request): request
    case .download(let request): request
    case .authentication(let request): request
    case .certificateError(let request): request
    case .contextMenu(let request): request
    case .color(let request): request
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

  init(id: UInt64, webView: WebView) {
    self.id = id
    self.webView = webView
  }

  /// Sends the answer once. A second answer, or one after the host withdrew the prompt, is
  /// reported as `WebLayerError.promptFinished` on the view.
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

  /// Finishes a prompt that needs no message (for example a non-overridable certificate error).
  func finishLocally() {
    guard !isFinished else { return }
    isFinished = true
    webView?.promptFinished(self)
  }

  func withdraw(reason: String) {
    cancellationReason = reason
    isFinished = true
  }
}

/// Which JavaScript dialog the page opened.
nonisolated public enum WebDialogKind: Sendable, Hashable {
  /// `alert()`.
  case alert
  /// `confirm()`.
  case confirm
  /// `prompt()`.
  case prompt
  /// The `beforeunload` "leave page?" confirmation.
  case beforeUnload

  init(wire value: UInt64) {
    switch OWLDialogKind(rawValue: value) {
    case .confirm: self = .confirm
    case .prompt: self = .prompt
    case .beforeUnload: self = .beforeUnload
    default: self = .alert
    }
  }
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
    kind = WebDialogKind(wire: fields.u64(.dialogKind) ?? 0)
    origin = fields.string(.origin).flatMap(URL.init(string:))
    message = fields.string(.message) ?? ""
    defaultText = fields.string(.defaultText) ?? ""
    isReload = fields.bool(.isReload)
    super.init(id: id, webView: webView)
  }

  /// Answers OK (alert, confirm, leave) or with `text` (prompt).
  public func accept(text: String? = nil) {
    var fields = WireEncoder().bool(.accepted, true)
    if let text { fields = fields.string(.text, text) }
    reply(.dialogReply, fields)
  }

  /// Answers Cancel (confirm and prompt return false and null; beforeunload stays).
  public func cancel() {
    reply(.dialogReply, WireEncoder().bool(.accepted, false))
  }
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
  /// Requests to loopback or private-network addresses, such as Okta FastPass probing Okta
  /// Verify on 127.0.0.1 (protocol 1.3; older hosts report them as `other`).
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
    origin = fields.string(.origin).flatMap(URL.init(string:))
    permissions = WebPermissions(rawValue: fields.u64(.permissions) ?? 0)
    super.init(id: id, webView: webView)
  }

  /// Grants the request.
  public func allow() { decide(.allow) }
  /// Denies the request.
  public func deny() { decide(.deny) }
  /// Closes the prompt without a decision; the page may ask again.
  public func dismiss() { decide(.dismiss) }

  private func decide(_ result: OWLPermissionResult) {
    reply(
      .permissionReply,
      WireEncoder()
        .u64(.permissionResult, result.rawValue)
        .u64(.permissions, result == .allow ? permissions.rawValue : 0))
  }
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
    origin = fields.string(.origin).flatMap(URL.init(string:))
    host = fields.string(.host) ?? ""
    port = Int(clamping: fields.u64(.port) ?? 0)
    realm = fields.string(.realm) ?? ""
    scheme = fields.string(.scheme) ?? ""
    isProxy = fields.bool(.isProxy)
    super.init(id: id, webView: webView)
  }

  /// Answers with credentials. They cross to the host once and are not stored by the web layer.
  public func respond(username: String, password: String) {
    reply(
      .authReply,
      WireEncoder().bool(.accepted, true).string(.username, username).string(.password, password))
  }

  /// Cancels; the load fails with an authentication error.
  public func cancel() {
    reply(.authReply, WireEncoder().bool(.accepted, false))
  }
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
    url = fields.string(.URL).flatMap(URL.init(string:))
    errorCode = Int(fields.i64(.errorCode) ?? 0)
    message = fields.string(.message) ?? ""
    subject = fields.string(.certSubject) ?? ""
    issuer = fields.string(.certIssuer) ?? ""
    validFrom = fields.double(.certValidStart).flatMap {
      $0 > 0 ? Date(timeIntervalSince1970: $0) : nil
    }
    validUntil = fields.double(.certValidExpiry).flatMap {
      $0 > 0 ? Date(timeIntervalSince1970: $0) : nil
    }
    isOverridable = fields.bool(.overridable)
    super.init(id: id, webView: webView)
  }

  /// Proceeds despite the error. Not overridable errors stay blocked and report
  /// `invalidArgument` on the view.
  public func proceed() {
    guard isOverridable else {
      webView?.lastError = .invalidArgument("This certificate error cannot be overridden.")
      webView?.changed()
      cancel()
      return
    }
    reply(.certificateReply, WireEncoder().bool(.accepted, true))
  }

  /// Stops the load; the page shows Chromium's error.
  public func cancel() {
    if isOverridable {
      reply(.certificateReply, WireEncoder().bool(.accepted, false))
    } else {
      finishLocally()
    }
  }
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
    guard hex.count == 7, hex.first == "#",
      hex.dropFirst().allSatisfy({ $0.isASCII && $0.isHexDigit })
    else {
      webView?.lastError = .invalidArgument("A color must be #rrggbb, not \(hex).")
      webView?.changed()
      cancel()
      return
    }
    reply(.colorReply, WireEncoder().bool(.accepted, true).string(.color, hex))
  }

  /// Leaves the input unchanged.
  public func cancel() {
    reply(.colorReply, WireEncoder().bool(.accepted, false))
  }
}

/// What a file chooser lets the user pick.
nonisolated public enum WebFileChooserMode: Sendable, Hashable {
  /// One existing file.
  case open
  /// One or more existing files.
  case openMultiple
  /// A folder (`webkitdirectory`).
  case openFolder
  /// A new file to save (File System Access `showSaveFilePicker`).
  case save

  init(wire value: UInt64) {
    switch OWLFileChooserMode(rawValue: value) {
    case .openMultiple: self = .openMultiple
    case .openFolder: self = .openFolder
    case .save: self = .save
    default: self = .open
    }
  }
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
    mode = WebFileChooserMode(wire: fields.u64(.fileChooserMode) ?? 0)
    title = fields.string(.title) ?? ""
    defaultPath = fields.string(.defaultText) ?? ""
    acceptTypes = try WireJSON.decode(
      [WebFileType].self, fields.string(.acceptTypes) ?? "[]", field: "AcceptTypes")
    super.init(id: id, webView: webView)
  }

  /// Answers with the chosen files. Each must be a file URL.
  public func choose(_ urls: [URL]) {
    guard urls.allSatisfy(\.isFileURL), !urls.isEmpty else {
      webView?.lastError = .invalidArgument("A file chooser answer needs at least one file URL.")
      webView?.changed()
      cancel()
      return
    }
    reply(
      .fileChooserReply,
      WireEncoder().bool(.accepted, true).string(.paths, WireJSON.encode(urls.map(\.path))))
  }

  /// Cancels; the input keeps its previous files.
  public func cancel() {
    reply(.fileChooserReply, WireEncoder().bool(.accepted, false))
  }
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
    downloadID = UInt32(truncatingIfNeeded: fields.u64(.downloadID) ?? 0)
    url = fields.string(.URL).flatMap(URL.init(string:))
    suggestedName = fields.string(.suggestedName) ?? ""
    mimeType = fields.string(.mimeType) ?? ""
    totalBytes = fields.i64(.totalBytes).flatMap { $0 >= 0 ? $0 : nil }
    super.init(id: id, webView: webView)
  }

  /// Starts the download into `destination` (a file URL) and adds it to `Session.downloads`.
  @discardableResult
  public func save(to destination: URL) -> WebDownload? {
    guard destination.isFileURL, let webView else {
      self.webView?.lastError = .invalidArgument("A download destination must be a file URL.")
      self.webView?.changed()
      cancel()
      return nil
    }
    let download = webView.session.downloads.started(by: self, viewID: webView.id, to: destination)
    reply(.downloadReply, WireEncoder().bool(.accepted, true).string(.path, destination.path))
    return download
  }

  /// Cancels before anything is written.
  public func cancel() {
    reply(.downloadReply, WireEncoder().bool(.accepted, false))
  }
}

/// Where a download stands.
nonisolated public enum WebDownloadState: Sendable, Hashable {
  /// Receiving data.
  case inProgress
  /// Paused by the user.
  case paused
  /// Finished; the file is at `destination`.
  case complete
  /// Cancelled.
  case cancelled
  /// Failed, for example because the network dropped.
  case interrupted

  init(wire value: UInt64) {
    switch OWLDownloadState(rawValue: value) {
    case .complete: self = .complete
    case .cancelled: self = .cancelled
    case .interrupted: self = .interrupted
    case .paused: self = .paused
    default: self = .inProgress
    }
  }

  /// Whether the download stopped for good.
  public var isFinal: Bool { self == .complete || self == .cancelled || self == .interrupted }
}

/// One download, updated as the host reports progress.
@Observable
public final class WebDownload: Identifiable {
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
    id = request.downloadID
    url = request.url
    suggestedName = request.suggestedName
    totalBytes = request.totalBytes
    self.destination = destination
    self.viewID = viewID
    self.session = session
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
    try session.post(
      .downloadControl, target: viewID,
      WireEncoder().u64(.downloadID, UInt64(id)).u64(.downloadCommand, command.rawValue))
  }
}

/// Every download in a session, newest first.
@Observable
public final class WebDownloadList {
  /// The downloads.
  public private(set) var items: [WebDownload] = []
  /// Called when a download is added or changes state.
  @ObservationIgnored public var onChange: ((WebDownload) -> Void)?
  @ObservationIgnored weak var session: Session?

  init() {}

  func started(by request: WebDownloadRequest, viewID: UInt64, to destination: URL)
    -> WebDownload?
  {
    guard let session else { return nil }
    let download = WebDownload(
      request: request, viewID: viewID, destination: destination, session: session)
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
      // Chromium reports progress before the destination is chosen; the record starts then.
      Logger.session.debug("Progress for download \(raw) before it was accepted.")
      return
    }
    download.receivedBytes = fields.i64(.receivedBytes) ?? download.receivedBytes
    download.totalBytes = fields.i64(.totalBytes).flatMap { $0 >= 0 ? $0 : nil }
    download.state = WebDownloadState(wire: fields.u64(.downloadState) ?? 0)
    onChange?(download)
  }

  /// Removes finished downloads from the list. Files stay on disk.
  public func clearFinished() {
    items.removeAll { $0.state.isFinal }
  }
}

/// JSON for the structured 1.1 fields (owl_protocol.h).
nonisolated enum WireJSON {
  static func decode<T: Decodable>(_ type: T.Type, _ json: String, field: String)
    throws(WebLayerError) -> T
  {
    do {
      return try JSONDecoder().decode(type, from: Data(json.utf8))
    } catch {
      throw .channelFailed("Field \(field) is not valid JSON: \(error.localizedDescription)")
    }
  }

  /// Only plain strings, numbers, arrays and structs come here; failure is a programming error.
  static func encode<T: Encodable>(_ value: T) -> String {
    let result = Result { () throws(WebLayerError) in try encoded(value) }
    guard case .success(let text) = result else { preconditionFailure("\(T.self): \(result)") }
    return text
  }

  static func encoded<T: Encodable>(_ value: T) throws(WebLayerError) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    let data: Data
    do {
      data = try encoder.encode(value)
    } catch {
      throw .invalidArgument("JSON encoding of \(T.self) failed: \(error.localizedDescription)")
    }
    return try text(ofJSON: data)
  }

  static func text(ofJSON data: Data) throws(WebLayerError) -> String {
    guard let text = String(bytes: data, encoding: .utf8) else {
      throw .invalidArgument("JSONEncoder produced invalid UTF-8.")
    }
    return text
  }
}

/// One item of the host's context menu model.
nonisolated public struct WebMenuItem: Sendable, Hashable, Decodable {
  /// What the item is.
  public enum Kind: String, Sendable, Hashable, Decodable {
    /// A plain command.
    case command
    /// A checkable command.
    case check
    /// A radio-group command.
    case radio
    /// A separator.
    case separator
    /// A submenu.
    case submenu
  }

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

  private enum CodingKeys: String, CodingKey {
    case id, kind, label, enabled, checked, items
  }

  /// Decodes one MenuItems entry; `items` is present only for submenus.
  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decode(Int.self, forKey: .id)
    kind = try container.decode(Kind.self, forKey: .kind)
    label = try container.decode(String.self, forKey: .label)
    enabled = try container.decode(Bool.self, forKey: .enabled)
    checked = try container.decode(Bool.self, forKey: .checked)
    items = try container.decodeIfPresent([Self].self, forKey: .items) ?? []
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

/// A context menu the page opened (right-click, Control-click). The host built the items; the
/// app can add its own (see `WebContextMenuPresenter`). Agent clicks never open one.
public final class WebContextMenu: WebPromptRequest {
  /// Where the menu opened, in view points (top-left origin).
  public let location: CGPoint
  /// The host's items.
  public let items: [WebMenuItem]
  /// The context the menu opened in.
  public let context: WebMenuContext

  init(id: UInt64, webView: WebView, fields: WireDecoder) throws(WebLayerError) {
    location = CGPoint(x: fields.double(.X) ?? 0, y: fields.double(.Y) ?? 0)
    items = try WireJSON.decode(
      [WebMenuItem].self, fields.string(.menuItems) ?? "[]", field: "MenuItems")
    context = try WireJSON.decode(
      WebMenuContext.self, fields.string(.menuParams) ?? "{}", field: "MenuParams")
    super.init(id: id, webView: webView)
  }

  /// Runs one of the host's commands.
  public func select(commandID: Int) {
    reply(.contextMenuReply, WireEncoder().i64(.commandID, Int64(commandID)))
  }

  /// Closes the menu without running a host command (also after running an app item).
  public func dismiss() {
    reply(.contextMenuReply, WireEncoder().i64(.commandID, -1))
  }
}

/// An item the app adds to a page's context menu.
public struct WebAppMenuItem {
  /// The label.
  public let title: String
  /// Runs when chosen.
  public let action: () -> Void

  /// Creates an item.
  public init(title: String, action: @escaping () -> Void) {
    self.title = title
    self.action = action
  }
}

/// Shows a `WebContextMenu` as a native `NSMenu` and answers it with the chosen command.
public enum WebContextMenuPresenter {
  /// Pops the menu up at its location in `view` (the view showing the page). `appItems` go
  /// first, above the host's items. The menu is answered when it closes.
  public static func present(
    _ menu: WebContextMenu, in view: NSView, appItems: [WebAppMenuItem] = []
  ) {
    let target = MenuTarget(menu: menu, appItems: appItems)
    let nsMenu = makeMenu(menu, appItems: appItems, target: target)
    // popUp blocks in a tracking loop until the menu closes.
    let opened = nsMenu.popUp(positioning: nil, at: menuPoint(menu.location, in: view), in: view)
    target.finish(menuOpened: opened)
  }

  /// The menu: the app's items, then the host's.
  static func makeMenu(
    _ menu: WebContextMenu, appItems: [WebAppMenuItem], target: MenuTarget
  ) -> NSMenu {
    let nsMenu = NSMenu(title: "")
    nsMenu.autoenablesItems = false
    for (index, item) in appItems.enumerated() {
      let menuItem = NSMenuItem(
        title: item.title, action: #selector(MenuTarget.runAppItem(_:)), keyEquivalent: "")
      menuItem.tag = index
      menuItem.target = target
      nsMenu.addItem(menuItem)
    }
    if !appItems.isEmpty, !menu.items.isEmpty {
      nsMenu.addItem(.separator())
    }
    add(menu.items, to: nsMenu, target: target)
    return nsMenu
  }

  /// Builds the NSMenu items for host items. Exposed for tests.
  static func add(_ items: [WebMenuItem], to menu: NSMenu, target: AnyObject) {
    for item in items {
      switch item.kind {
      case .separator:
        menu.addItem(.separator())
      case .submenu:
        let parent = NSMenuItem(title: item.label, action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: item.label)
        submenu.autoenablesItems = false
        add(item.items, to: submenu, target: target)
        parent.submenu = submenu
        parent.isEnabled = item.enabled
        menu.addItem(parent)
      case .command, .check, .radio:
        let menuItem = NSMenuItem(
          title: item.label, action: #selector(MenuTarget.runHostItem(_:)), keyEquivalent: "")
        menuItem.tag = item.id
        menuItem.target = target
        menuItem.isEnabled = item.enabled
        menuItem.state = item.checked ? .on : .off
        menu.addItem(menuItem)
      }
    }
  }

  private static func menuPoint(_ location: CGPoint, in view: NSView) -> NSPoint {
    view.isFlipped ? location : NSPoint(x: location.x, y: view.bounds.height - location.y)
  }
}

/// Collects the choice; answers the host exactly once.
final class MenuTarget: NSObject {
  let menu: WebContextMenu
  let appItems: [WebAppMenuItem]
  var chosenHostCommand: Int?
  var chosenAppItem: Int?

  init(menu: WebContextMenu, appItems: [WebAppMenuItem]) {
    self.menu = menu
    self.appItems = appItems
  }

  @objc func runHostItem(_ sender: NSMenuItem) {
    chosenHostCommand = sender.tag
  }

  @objc func runAppItem(_ sender: NSMenuItem) {
    chosenAppItem = sender.tag
  }

  func finish(menuOpened: Bool) {
    if !menuOpened {
      Logger.view.error("The context menu could not be shown.")
    }
    if let command = chosenHostCommand {
      menu.select(commandID: command)
      return
    }
    menu.dismiss()
    if let index = chosenAppItem, appItems.indices.contains(index) {
      appItems[index].action()
    }
  }
}

/// Where a page asked a new browsing context to open.
nonisolated public enum WebPopupDisposition: Sendable, Hashable {
  /// The same view (rare; usually handled in place).
  case currentTab
  /// A new foreground tab (target=_blank, Command-Shift-click).
  case foregroundTab
  /// A new background tab (Command-click, middle-click).
  case backgroundTab
  /// A popup window (window.open with features).
  case popup
  /// A new window (Shift-click).
  case window

  init(wire value: UInt64) {
    switch OWLDisposition(rawValue: value) {
    case .currentTab: self = .currentTab
    case .backgroundTab: self = .backgroundTab
    case .popup: self = .popup
    case .window: self = .window
    default: self = .foregroundTab
    }
  }
}

/// Which page-opened windows are allowed. The host applies it synchronously.
nonisolated public enum WebPopupPolicy: Sendable, Hashable {
  /// Every window.open and target=_blank opens a view.
  case allow
  /// Only opens that follow a user gesture are allowed. The default.
  case requireUserGesture
  /// Every open is blocked and reported.
  case block

  var wire: OWLPopupPolicy {
    switch self {
    case .allow: .allow
    case .requireUserGesture: .requireGesture
    case .block: .block
    }
  }
}

/// A view the page opened. It shares the opener's profile and, for window.open and
/// target=_blank, keeps `window.opener`.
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

/// Declarative navigation rules a view enforces in the host for every navigation, including
/// redirects and page-initiated ones. They match OmnigentBrowser's `AgentURLRules`.
nonisolated public struct WebNavigationRules: Sendable, Hashable, Codable {
  /// Allowed schemes, lowercase; empty allows all.
  public var schemes: [String]
  /// Host patterns that are allowed; empty allows every host the other rules allow. A pattern
  /// matches the host and its subdomains.
  public var allow: [String]
  /// Host patterns that are always blocked. Deny wins over allow.
  public var deny: [String]
  /// Blocks IP literals outside public unicast space (cloud metadata, RFC 1918, link-local).
  public var blockPrivateAddresses: Bool
  /// Allows loopback hosts even when private addresses are blocked or an allow list is set.
  public var allowLoopback: Bool

  /// Creates rules.
  public init(
    schemes: [String] = ["http", "https"], allow: [String] = [], deny: [String] = [],
    blockPrivateAddresses: Bool = true, allowLoopback: Bool = false
  ) {
    self.schemes = schemes
    self.allow = allow
    self.deny = deny
    self.blockPrivateAddresses = blockPrivateAddresses
    self.allowLoopback = allowLoopback
  }

  var json: String { WireJSON.encode(self) }
}
