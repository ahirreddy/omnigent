import Foundation
import Observation
import OmnigentPlatform

/// A collapse or expansion can finish after a session switch. Report it only to the
/// current panel and ignore late notifications from an earlier hand-off.
@MainActor
@Observable
final class InspectorColumnRelay {
  /// The binding of the column's latest update.
  @ObservationIgnored private var handed: NativeValue<Bool>?
  /// What that binding handed out.
  @ObservationIgnored private var handedValue = false
  /// The column has reported what it was handed last, or was made with it.
  @ObservationIgnored private var isSettled = true
  /// Reflect the previous position for one update before restoring the requested one.
  private var isShowingLeftover = false
  /// Whether that hand-off left the column shown.
  @ObservationIgnored private var leftoverShown = false
  /// Ends the leftover's update.
  @ObservationIgnored private var restore: Task<Void, Never>?

  /// Notes what the column is handed in this update.
  /// - Parameter binding: The column's binding in this update.
  func hand(_ binding: NativeValue<Bool>) {
    let value = binding.wrappedValue
    if handed != nil, value != handedValue { isSettled = false }
    handed = binding
    handedValue = value
    if isShowingLeftover, restore == nil {
      restore = Task { @MainActor [weak self] in
        self?.isShowingLeftover = false
        self?.restore = nil
      }
    }
  }

  /// Whether the column shows.
  var isPresented: Bool {
    get { isShowingLeftover ? leftoverShown : handed?.wrappedValue ?? false }
    set { report(newValue) }
  }

  /// The column reports whether it shows. Showing what it was handed chooses nothing; anything
  /// else before that is the end of an earlier collapse or expand: it is dropped, and the column
  /// moved to what it was handed. Once settled, a change (the column dragged shut) goes to the
  /// binding it was handed last.
  /// - Parameter isShown: Whether the column shows.
  func report(_ isShown: Bool) {
    if isShown == handedValue {
      isSettled = true
    } else if isSettled {
      // The column shows this already: handing it back is no change to wait on.
      handedValue = isShown
      handed?.wrappedValue = isShown
    } else {
      leftoverShown = isShown
      isShowingLeftover = true
    }
  }
}
