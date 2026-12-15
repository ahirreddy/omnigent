import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

/// An extension's page at `/extensions/<extension id>/<route>`: a spinner while the extensions
/// are read, the page once its extension lists it, else "Page not found", as the web's
/// `ExtensionPageRoute`. The page mounts while it shows and is torn down when it leaves.
struct ExtensionPageAdapter: PageAdapter {
  let connection: ConnectionStore
  let extensionID: String
  let route: String
  /// Shows a destination: another page of the extension, or a session.
  let show: @MainActor (SidebarDestination) -> Void
  /// Opens New session, filed into a project when given.
  let newSession: @MainActor (ProjectSummary?) -> Void

  var local = NativeValue<ExtensionPageController?>.local(nil)
  var identity: AnyHashable { ObjectIdentifier(connection) }

  func render(in page: PageAdapterContent<Self>) {
    let open = page.context.openURL
    page.load("mount", key: mountKey) { mount(open: open) }
    if let controller = local.value {
      page.show(
        ExtensionPageView(
          state: controller.state, channel: controller.channel,
          actions: ExtensionPageActions(
            retry: { controller.retry() },
            themeChanged: { controller.themeChanged(dark: $0) })))
    } else {
      page.show(
        ExtensionPageView(
          state: ExtensionPageState(title: "", phase: isReading ? .loading : .notFound),
          channel: ExtensionFrameChannel(), actions: .inert))
    }
  }

  func stop() { local.value?.stop() }

  private var resolved: (Extension, ExtensionPage)? {
    connection.extensions?.page(extensionID: extensionID, route: route)
  }

  private var isReading: Bool { connection.extensions?.isLoading == true }

  /// Changes when the page changes or its extension is first listed.
  private var mountKey: String {
    "\(extensionID)/\(route)/\(resolved?.1.id ?? "")"
  }

  private func mount(open: @escaping @MainActor (URL) -> Void) {
    let controller = local.value
    guard let resolved else {
      controller?.stop()
      local.value = nil
      return
    }
    let (item, page) = resolved
    if let controller, controller.matches(item, page) {
      controller.start()
      return
    }
    controller?.stop()
    let made = Self.controller(
      item, page: page, connection: connection,
      routes: ExtensionNavigationRoutes(
        show: show, newSession: newSession, openExternal: open))
    local.value = made
    made.start()
  }

  /// A mount of `page` over the connection's core, extensions and lists.
  static func controller(
    _ item: Extension, page: ExtensionPage, connection: ConnectionStore,
    routes: ExtensionNavigationRoutes
  ) -> ExtensionPageController {
    let server = connection.connectedServer
    let storage = server.map {
      ExtensionUserStorage(server: $0.baseUrl, userID: $0.userId, extensionID: item.id)
    }
    let services = LiveExtensionHostServices(
      extensionItem: item, connection: connection, routes: routes, storage: storage)
    let extensions = connection.extensions
    let core = connection.core
    let controller = ExtensionPageController(
      extensionItem: item, page: page,
      bundle: ExtensionBundleSource(
        read: { extensionID, url in
          guard let core else { throw LiveExtensionHostServices.unavailable("Extension bundle") }
          return try await core.extensionAsset(extensionId: extensionID, url: url)
        },
        refresh: { await extensions?.reload() ?? [] }),
      services: services)
    services.isDark = { [weak controller] in controller?.isDark ?? false }
    return controller
  }
}
