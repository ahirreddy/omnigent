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

struct SessionCreatorTooltip: ViewModifier {
  let session: SessionSummary
  let info: SessionRowInfo
  let family: String?
  let now: Date?
  let lookup: SessionCreatorLookup?
  let hovered: Bool

  private struct Request: Equatable {
    let owner: ObjectIdentifier
    let session: String
    let creator: String
  }

  @State private var resolved: (request: Request, title: String?)?
  private var request: Request? {
    guard hovered, let lookup, let creator = info.creatorSessionID else { return nil }
    return Request(owner: lookup.owner, session: session.id, creator: creator)
  }

  func body(content: Content) -> some View {
    if info.creatorSessionID == nil {
      content.help(SessionRowTooltip.text(session, info: info, now: now ?? Date(), family: family))
    } else {
      let request = self.request
      let title = resolved?.request == request ? resolved?.title : request.map { _ in "…" }
      content
        .help(
          SessionRowTooltip.text(
            session, info: info, now: now ?? Date(), family: family, creatorTitle: title)
        )
        .task(id: request) {
          resolved = nil
          guard let request, let lookup else { return }
          do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
          let title = await lookup.read(request.creator)
          guard !Task.isCancelled else { return }
          resolved = (request, title)
        }
    }
  }
}
