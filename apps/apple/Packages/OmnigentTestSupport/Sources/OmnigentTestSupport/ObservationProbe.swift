import Observation
import Synchronization

/// Whether `change` notifies an observation tracker that executed `read`.
public func observationNotifies(_ read: () -> Void, when change: () -> Void) -> Bool {
  let notified = Mutex(false)
  withObservationTracking(read) { notified.withLock { $0 = true } }
  change()
  return notified.withLock { $0 }
}
