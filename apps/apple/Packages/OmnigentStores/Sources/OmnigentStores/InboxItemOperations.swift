/// Completion of one bounded mark-all request from the Inbox.
public enum InboxReadOutcome: Equatable {
  case done
  case partial
  case failed
}

/// Order reads, individual mutations and bulk receipts for a single account's cached feed.
final class InboxItemOperations {
  private var busy = false
  private var waiters: [CheckedContinuation<Void, Never>] = []

  func enter() async {
    if busy {
      await withCheckedContinuation { waiters.append($0) }
    } else {
      busy = true
    }
  }

  func leave() {
    if waiters.isEmpty {
      busy = false
    } else {
      waiters.removeFirst().resume()
    }
  }
}
