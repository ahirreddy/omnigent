#if os(macOS) || os(iOS)
  import Observation

  /// A mounted heading reads each hidden session once, then only the members whose activity changes.
  @MainActor final class SidebarHiddenActivity {
    private final class Member {
      var fallback: SidebarMarker?
      var usesFallback = true
      var occurrences = 1
      var marker: SidebarMarker?
      var worker: Task<Void, Never>?
      deinit { worker?.cancel() }
    }

    private var members: [String: Member] = [:]
    private var totals = SidebarMarkerTotals()
    private var owner: ObjectIdentifier?
    private var pending: SidebarHiddenMarker?
    private var queued = false
    private var applying = false
    private var published: SidebarMarker?
    private var hasPublished = false
    private var deliver: ((SidebarMarker?) -> Void)?

    func show(_ hidden: SidebarHiddenMarker?, apply: @escaping (SidebarMarker?) -> Void) {
      deliver = apply
      guard let hidden, !hidden.sessions.isEmpty, hidden.live != nil else {
        cancel()
        apply(hidden?.marker)
        return
      }
      pending = hidden
      guard !queued else { return }
      queued = true
      MainRunLoop.perform { [weak self] in
        MainActor.assumeIsolated {
          self?.queued = false
          self?.startIfNeeded()
        }
      }
    }

    func startIfNeeded() {
      guard let hidden = pending, let live = hidden.live else { return }
      pending = nil
      applying = true
      defer {
        applying = false
        publish()
      }
      if owner != ObjectIdentifier(live.rowSource) {
        members.removeAll()
        totals = SidebarMarkerTotals()
        owner = ObjectIdentifier(live.rowSource)
      }
      var previous = members
      for session in hidden.sessions {
        let fallback = SidebarMarker.hidden(hidden.state.rowContent(session))
        if let member = previous.removeValue(forKey: session.id) {
          totals.add(member.marker, count: 1 - member.occurrences)
          member.occurrences = 1
          member.fallback = fallback
          if member.usesFallback { set(fallback, for: member) }
        } else if let member = members[session.id] {
          member.occurrences += 1
          totals.add(member.marker, count: 1)
        } else {
          follow(session.id, live: live, fallback: fallback)
        }
      }
      for (id, member) in previous {
        totals.add(member.marker, count: -member.occurrences)
        member.worker?.cancel()
        members.removeValue(forKey: id)
      }
    }

    func detach() {
      pending = nil
      hasPublished = false
      deliver = nil
    }

    func cancel() {
      detach()
      members.removeAll()
      totals = SidebarMarkerTotals()
      owner = nil
      published = nil
    }

    private func follow(_ id: String, live: SidebarLive, fallback: SidebarMarker?) {
      let member = Member()
      member.fallback = fallback
      members[id] = member
      member.worker = Task.immediate { @MainActor [weak self, weak member] in
        for await row in Observations({ live.row(id, false) }) {
          guard !Task.isCancelled, let self, let member else { return }
          member.usesFallback = row == nil
          if let row {
            set(SidebarMarker.hidden(row), for: member)
          } else {
            set(member.fallback, for: member)
          }
        }
      }
    }

    private func set(_ marker: SidebarMarker?, for member: Member) {
      guard member.marker != marker else { return }
      totals.add(member.marker, count: -member.occurrences)
      totals.add(marker, count: member.occurrences)
      member.marker = marker
      if !applying { publish() }
    }

    private func publish() {
      let next = totals.strongest
      guard !hasPublished || next != published else { return }
      hasPublished = true
      published = next
      deliver?(next)
    }
  }
#endif
