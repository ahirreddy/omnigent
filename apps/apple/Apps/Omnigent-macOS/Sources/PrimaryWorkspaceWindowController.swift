import AppKit
import Observation
import OmnigentDesktop
import OmnigentPlatform
import OmnigentUIComponents

/// An independently restorable workspace opened from File or a routed request.
@MainActor
final class PrimaryWorkspaceWindowController: NSWindowController, NSWindowDelegate,
  MacWorkspaceCommandProvider
{
  static weak var restorationDelegate: OmnigentMacAppDelegate?
  private let binding: WindowBinding
  private let workspace: ServerWindowWorkspace
  private let edits: UnsavedEditsWindowGuard
  private var lifetime: Task<Void, Never>?
  var workspaceCommandValues: NativeViewContext? {
    (window?.contentViewController?.view as? ServerWorkspaceView)?.commandValues
  }
  var didClose: (() -> Void)?

  init(
    id: ServerWindowID, registry: ServerWindowRegistry, restoring: Bool,
    root: (NativeValue<ServerWindowID>) -> ServerWindowRoot
  ) {
    let binding = WindowBinding(id)
    self.binding = binding
    let window = ServerWindowScene.makeWindow(id)
    #if DEBUG
      ChaosDriver.observeToolbar(in: window)
    #endif
    window.restorationClass = Self.self
    window.isRestorable = true
    registry.attach(window, to: id, restoringSharedFrame: !restoring)
    var content = root(NativeValue.constant(binding).id)
    content.owner = .appKit
    let workspace = content.workspace
    self.workspace = workspace
    edits = UnsavedEditsWindowGuard { [weak workspace] in workspace?.session }
    registry.setSettingsPage(for: id.instance, ServerWindowRoot.windowPage(workspace.settings))
    let host = NSViewController()
    let view = content.makeView()
    host.view = view
    window.contentViewController = host
    window.setContentSize(ServerWindowMetrics.defaultSize)
    window.center()
    super.init(window: window)
    window.delegate = self
    binding.window = window
    workspace.styleDidChange = { [weak window] in window?.invalidateRestorableState() }
    workspace.sidebarVisibility.didChange = workspace.styleDidChange
    lifetime = Task { [session = view.session, content] in await content.run(session) }
  }

  deinit { lifetime?.cancel() }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func windowShouldClose(_ sender: NSWindow) -> Bool { edits.windowShouldClose(sender) }

  func windowWillClose(_ notification: Notification) {
    lifetime?.cancel()
    lifetime = nil
    didClose?()
  }

  func window(_ window: NSWindow, willEncodeRestorableState state: NSCoder) {
    if let url = binding.id.serverURL { state.encode(url.absoluteString, forKey: Self.serverKey) }
    state.encode(workspace.sidebarVisibility.isHidden, forKey: Self.sidebarKey)
    state.encode(workspace.transcriptStyle, forKey: Self.styleKey)
  }

  private static let serverKey = "serverURL"
  private static let sidebarKey = "sidebarHidden"
  private static let styleKey = "transcriptStyle"

  @Observable fileprivate final class WindowBinding {
    var id: ServerWindowID {
      didSet { if oldValue != id { window?.invalidateRestorableState() } }
    }
    @ObservationIgnored weak var window: NSWindow?
    init(_ id: ServerWindowID) { self.id = id }
  }
}

extension PrimaryWorkspaceWindowController: NSWindowRestoration {
  static func restoreWindow(
    withIdentifier identifier: NSUserInterfaceItemIdentifier, state: NSCoder,
    completionHandler: @escaping (NSWindow?, (any Error)?) -> Void
  ) {
    guard let id = restoredID(identifier, state: state), let restorationDelegate else {
      completionHandler(nil, nil)
      return
    }
    let owner = restorationDelegate.primaryWorkspace(id, restoredState: state)
    completionHandler(owner.window, nil)
  }

  static func restorePreferences(_ workspace: ServerWindowWorkspace, from state: NSCoder) {
    if state.containsValue(forKey: sidebarKey) {
      workspace.sidebarVisibility.restore(isHidden: state.decodeBool(forKey: sidebarKey))
    }
    if state.containsValue(forKey: styleKey),
      let style = state.decodePropertyList(forKey: styleKey) as? String
    {
      workspace.transcriptStyle = TranscriptStyle(rawValue: style)?.rawValue ?? ""
    }
  }

  static func restoredID(_ identifier: NSUserInterfaceItemIdentifier, state: NSCoder)
    -> ServerWindowID?
  {
    guard let instance = UUID(uuidString: identifier.rawValue) else { return nil }
    guard state.containsValue(forKey: serverKey) else {
      return ServerWindowID(instance: instance, serverURL: nil)
    }
    guard let string = state.decodePropertyList(forKey: serverKey) as? String,
      let url = URL(string: string)
    else { return nil }
    return ServerWindowID(instance: instance, serverURL: url)
  }
}
