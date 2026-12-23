import Foundation
import Network

/// Look for the service named in the camera confirmation on a different Wi-Fi path.
struct NearbyMacDiscovery: Sendable {
  let browser: NWBrowser
  private let id: UUID

  init(id: UUID) {
    self.id = id
    let parameters = NWParameters.tcp
    parameters.includePeerToPeer = true
    parameters.requiredInterfaceType = .wifi
    browser = NWBrowser(
      for: .bonjour(type: PairedWorkspaceChannel.serviceType, domain: "local."), using: parameters)
  }

  func find(alternativeTo lan: NWInterface?) async throws -> NWEndpoint? {
    let (events, result) = AsyncStream<[NWInterface]>.makeStream(
      bufferingPolicy: .bufferingNewest(1))
    browser.browseResultsChangedHandler = { [id] services, _ in
      let interfaces = services.flatMap { service -> [NWInterface] in
        guard case .service(let name, _, _, _) = service.endpoint, UUID(uuidString: name) == id
        else { return [] }
        return service.interfaces.filter { $0.type == .wifi }
      }
      result.yield(interfaces)
    }
    browser.stateUpdateHandler = { state in
      switch state {
      case .cancelled, .failed: result.finish()
      default: break
      }
    }
    let deadline = Task {
      do { try await Task.sleep(for: .seconds(3)) } catch { return }
      result.finish()
    }
    defer {
      deadline.cancel()
      result.finish()
      browser.cancel()
    }
    browser.start(queue: PairedWorkspaceChannel.queue)
    var fallback: NWEndpoint?
    for await interfaces in events {
      fallback = Self.endpoint(id: id, interfaces: interfaces, avoiding: lan)
      if case .service(_, _, _, .some) = fallback { break }
    }
    try Task.checkCancellation()
    return fallback
  }

  static func endpoint(id: UUID, interfaces: [NWInterface], avoiding lan: NWInterface?)
    -> NWEndpoint?
  {
    guard !interfaces.isEmpty else { return nil }
    // If only the original route is visible, let Bonjour resolve any path that appears later.
    let alternate = lan.flatMap { failed in interfaces.first { $0 != failed } }
    return .service(
      name: id.uuidString, type: PairedWorkspaceChannel.serviceType, domain: "local.",
      interface: alternate)
  }
}
