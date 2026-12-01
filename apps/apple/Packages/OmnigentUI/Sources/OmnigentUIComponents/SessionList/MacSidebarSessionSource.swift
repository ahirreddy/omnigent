#if os(macOS)
  import Observation

  struct MacSidebarSessionSource {
    var selected: Bool
    var drag: SidebarRowDrag
    var box: SidebarBoxPart?
    var snapshot: SidebarRowContent
    var live: SidebarLive?
    var row: @MainActor (SidebarRowContent) -> SessionRow
    var drop: @MainActor (SidebarDragItem, SidebarRowDropZone) -> Bool
  }

  /// Keep the store subscription when a table update only rebinds the row's presentation and actions.
  @MainActor @Observable final class MacSidebarSessionFeed {
    private struct Subscription: Equatable {
      let store: ObjectIdentifier
      let sessionID: String
      let showsDraft: Bool
    }

    private(set) var latest: SidebarRowContent?
    @ObservationIgnored private var subscription: Subscription?
    @ObservationIgnored private let observation = MacSidebarCellObservation()

    func follow(_ source: MacSidebarSessionSource) {
      let next = source.live.map {
        Subscription(
          store: ObjectIdentifier($0.rowSource), sessionID: source.snapshot.session.id,
          showsDraft: !source.selected)
      }
      guard subscription != next else { return }
      cancel()
      guard let next, let live = source.live else { return }
      subscription = next
      observation.observe {
        live.row(next.sessionID, next.showsDraft)
      } apply: { [weak self] in
        self?.latest = $0
      }
    }

    func startIfNeeded() { observation.startIfNeeded() }

    func cancel() {
      observation.cancel()
      subscription = nil
      latest = nil
    }
  }
#endif
