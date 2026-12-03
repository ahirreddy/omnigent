import AppKit
import OmnigentDesktop
import OmnigentPlatform
import SwiftUI

/// An independently restorable workspace opened from File or a routed request.
@MainActor
final class PrimaryWorkspaceWindowController: NSWindowController, NSWindowDelegate,
  MacWorkspaceCommandProvider
{
  static weak var restorationDelegate: OmnigentMacAppDelegate?
  private let binding: WindowBinding
  var workspaceCommandValues: FocusedValues? { binding.commands }
  var didClose: (() -> Void)?

  init(
    id: ServerWindowID, registry: ServerWindowRegistry, restoring: Bool,
    root: @escaping (Binding<ServerWindowID>) -> ServerWindowRoot
  ) {
    let binding = WindowBinding(id)
    self.binding = binding
    let size = ServerWindowMetrics.defaultSize
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: size),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.title = "Omnigent"
    window.toolbarStyle = .unified
    window.contentMinSize = ServerWindowMetrics.minimumSize
    window.identifier = NSUserInterfaceItemIdentifier(id.instance.uuidString)
    window.restorationClass = Self.self
    window.isRestorable = true
    registry.attach(window, to: id.instance, restoringSharedFrame: !restoring)
    let host = NSHostingController(rootView: Root(binding: binding, content: root))
    host.sceneBridgingOptions = [.title, .toolbars]
    host.sizingOptions = []
    window.contentViewController = host
    window.setContentSize(size)
    window.center()
    super.init(window: window)
    window.delegate = self
    binding.window = window
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func windowWillClose(_ notification: Notification) { didClose?() }

  func window(_ window: NSWindow, willEncodeRestorableState state: NSCoder) {
    if let url = binding.id.serverURL { state.encode(url.absoluteString, forKey: Self.serverKey) }
  }

  private static let serverKey = "serverURL"

  @Observable fileprivate final class WindowBinding {
    var id: ServerWindowID {
      didSet { if oldValue != id { window?.invalidateRestorableState() } }
    }
    var commands: FocusedValues?
    @ObservationIgnored weak var window: NSWindow?
    init(_ id: ServerWindowID) { self.id = id }
  }

  private struct Root: View {
    @Bindable var binding: WindowBinding
    let content: (Binding<ServerWindowID>) -> ServerWindowRoot
    var body: some View {
      content($binding.id)
        .background { MacWorkspaceCommandReader { binding.commands = $0 } }
    }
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
    completionHandler(restorationDelegate.primaryWorkspace(id, restoring: true).window, nil)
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
