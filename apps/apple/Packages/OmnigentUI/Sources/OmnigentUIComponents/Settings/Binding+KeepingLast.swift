import Foundation
import OmnigentPlatform

extension NativeValue {
  /// Unwraps `base`, or `nil` when it holds nothing. Unlike `NativeValue($optional)`, this survives
  /// `base` clearing while views bound to it are still up: `NativeValue($optional)` crashes them on
  /// their last read.
  init?(keepingLast base: NativeValue<Value?>) {
    guard let current = base.wrappedValue else { return nil }
    self.init(get: { base.wrappedValue ?? current }, set: { base.wrappedValue = $0 })
  }
}
