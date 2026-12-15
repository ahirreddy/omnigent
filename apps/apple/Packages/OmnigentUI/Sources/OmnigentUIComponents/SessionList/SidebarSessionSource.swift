struct SidebarSessionSource {
  struct Identity: Equatable {
    let account: String?
    let sessionID: String
  }

  var account: String?
  var identity: Identity { Identity(account: account, sessionID: snapshot.session.id) }
  var selected: Bool
  var drag: SidebarRowDrag
  var box: SidebarBoxPart?
  var snapshot: SidebarRowContent
  var live: SidebarLive?
  var row: @MainActor (SidebarRowContent) -> SessionRow
  var drop: @MainActor (SidebarDragItem, SidebarRowDropZone) -> Bool
}

/// Keep the store subscription when a table update only rebinds the row's presentation and actions.
@MainActor final class SidebarSessionFeed {
  private struct Subscription: Equatable {
    let store: ObjectIdentifier
    let identity: SidebarSessionSource.Identity
    let showsDraft: Bool
  }

  private var latest: SidebarRowContent?
  private var subscription: Subscription?
  private let observation = SidebarCellObservation()
  private var display: ((SidebarRowContent?) -> Void)?

  func follow(_ source: SidebarSessionSource, apply: @escaping (SessionRow) -> Void) {
    let next = source.live.map {
      Subscription(
        store: ObjectIdentifier($0.rowSource), identity: source.identity,
        showsDraft: !source.selected)
    }
    let changed = next != subscription
    if changed { cancel() }
    display = { apply(source.row($0 ?? source.snapshot)) }
    display?(latest)
    guard changed, let next, let live = source.live else { return }
    subscription = next
    observation.observe {
      live.row(next.identity.sessionID, next.showsDraft)
    } apply: { [weak self] content in
      guard let self, latest != content else { return }
      latest = content
      display?(content)
    }
  }

  func startIfNeeded() { observation.startIfNeeded() }

  func cancel() {
    observation.cancel()
    display = nil
    subscription = nil
    latest = nil
  }
}

extension SidebarView {
  func tableSession(
    _ summary: SessionSummary, place: SidebarRowPlace, box: SidebarBoxPart? = nil
  )
    -> SidebarSessionSource
  {
    let selected =
      selection == state.destination(of: summary) || state.gridSessions.contains(summary.id)
    let snapshot = state.rowContent(summary)
    let drag = rowDrag(summary, family: place.family)
    return SidebarSessionSource(
      account: state.disclosureAccount, selected: selected, drag: drag, box: box,
      snapshot: snapshot, live: actions.live,
      row: { content in
        sessionRow(content.current(live: nil, showsDraft: !selected), place: place)
      },
      drop: { item, zone in
        !isBulkSelecting
          && dropHandler.rowDrop(item, on: summary, zone: zone, target: place.target)
      })
  }
}
