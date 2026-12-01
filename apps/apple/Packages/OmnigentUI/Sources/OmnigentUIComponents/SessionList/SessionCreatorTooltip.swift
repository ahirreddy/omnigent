import SwiftUI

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

struct SessionCreatorTooltip: ViewModifier {
  let session: SessionSummary
  let info: SessionRowInfo
  let family: String?
  let now: Date?
  let lookup: SessionCreatorLookup?
  let hovered: Bool

  @State private var resolved: (request: SessionCreatorLookup.Request, title: String?)?
  func body(content: Content) -> some View {
    if info.creatorSessionID == nil {
      content.help(SessionRowTooltip.text(session, info: info, now: now ?? Date(), family: family))
    } else {
      let request = lookup?.request(
        for: session.id, creator: info.creatorSessionID, hovered: hovered)
      let title = resolved?.request == request ? resolved?.title : request.map { _ in "…" }
      content
        .help(
          SessionRowTooltip.text(
            session, info: info, now: now ?? Date(), family: family, creatorTitle: title)
        )
        .task(id: request) {
          resolved = nil
          guard let request, let lookup else { return }
          let title = await lookup.title(afterHover: request)
          guard !Task.isCancelled else { return }
          resolved = (request, title)
        }
    }
  }
}
