import Foundation

/// Reads metadata through the active connection, scoped to this account’s current access.
public struct SessionCreatorLookup {
  let owner: ObjectIdentifier
  let read: @MainActor (String) async -> String?

  /// Creates a reader that is invalidated when the connection replaces its store.
  public init(owner: AnyObject, read: @escaping @MainActor (String) async -> String?) {
    self.owner = ObjectIdentifier(owner)
    self.read = read
  }
}

extension SessionCreatorLookup {
  struct Request: Equatable {
    let owner: ObjectIdentifier
    let session: String
    let creator: String
  }

  func request(for session: String, creator: String?, hovered: Bool) -> Request? {
    guard hovered, let creator else { return nil }
    return Request(owner: owner, session: session, creator: creator)
  }

  @MainActor func title(afterHover request: Request) async -> String? {
    do { try await Task.sleep(for: .milliseconds(200)) } catch { return nil }
    return await read(request.creator)
  }
}
