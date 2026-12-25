#if os(macOS)
  import Foundation
  import os
  @_cdecl("omnigent_view_testing_track_pauses") func trackPauses() { PauseTracker.install() }
  enum PauseTracker {
    static let pauseBegan = Notification.Name("OmnigentPauseBegan")
    static let secondsKey = "seconds"
    private static let ends = OSAllocatedUnfairLock(initialState: [CFAbsoluteTime]())
    private static let installation = OSAllocatedUnfairLock(initialState: false)
    static let wakeGrace: Double = 0.05
    static func install() {
      guard
        installation.withLock({ installed in
          defer { installed = true }
          return !installed
        })
      else { return }
      NotificationCenter.default.addObserver(forName: pauseBegan, object: nil, queue: nil) { note in
        if let seconds = note.userInfo?[secondsKey] as? Double, seconds > 0 {
          noteEnd(CFAbsoluteTimeGetCurrent() + seconds + wakeGrace)
        }
      }
    }
    static func noteEnd(_ end: CFAbsoluteTime) {
      let now = CFAbsoluteTimeGetCurrent()
      ends.withLock {
        $0.removeAll { $0 <= now }
        $0.append(end)
      }
    }
    static func hasPause(endingBefore deadline: CFAbsoluteTime) -> Bool {
      let now = CFAbsoluteTimeGetCurrent()
      return ends.withLock { $0.contains { $0 > now && $0 < deadline } }
    }
  }
#endif
