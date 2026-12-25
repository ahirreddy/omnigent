import Foundation
import ObjectiveC
import UserNotifications
import os

// Silences UNUserNotificationCenter in the test host so unit tests do not affect the user's app.
enum TestHostNotifications {
  private typealias Add =
    @convention(c) (
      UNUserNotificationCenter, Selector, UNNotificationRequest,
      (@convention(block) (NSError?) -> Void)?
    ) -> Void
  private typealias Authorize =
    @convention(c) (
      UNUserNotificationCenter, Selector, UInt, (@convention(block) (Bool, NSError?) -> Void)?
    ) -> Void
  private typealias SetBadge =
    @convention(c) (
      UNUserNotificationCenter, Selector, Int, (@convention(block) (NSError?) -> Void)?
    ) -> Void
  private typealias TakeObject =
    @convention(c) (UNUserNotificationCenter, Selector, AnyObject?) -> Void
  private typealias TakeNothing = @convention(c) (UNUserNotificationCenter, Selector) -> Void
  private static let suppressed = OSAllocatedUnfairLock(initialState: 0)
  static var suppressedCount: Int { suppressed.withLock { $0 } }

  static func install() throws(TestHost.IsolationError) {
    let add: Add = { _, _, _, done in
      Self.suppressed.withLock { $0 += 1 }
      done?(nil)
    }
    let authorize: Authorize = { _, _, _, done in done?(false, nil) }
    let setBadge: SetBadge = { _, _, _, done in done?(nil) }
    let ignoreObject: TakeObject = { _, _, _ in }
    let ignore: TakeNothing = { _, _ in }
    try replace("addNotificationRequest:withCompletionHandler:", with: add)
    try replace("requestAuthorizationWithOptions:completionHandler:", with: authorize)
    try replace("setBadgeCount:withCompletionHandler:", with: setBadge)
    for name in [
      "setDelegate:", "setNotificationCategories:",
      "removeDeliveredNotificationsWithIdentifiers:",
      "removePendingNotificationRequestsWithIdentifiers:",
    ] { try replace(name, with: ignoreObject) }
    for name in ["removeAllDeliveredNotifications", "removeAllPendingNotificationRequests"] {
      try replace(name, with: ignore)
    }
  }
  static func replace<Function>(_ name: String, with function: Function)
    throws(TestHost.IsolationError)
  {
    guard
      let method = unsafe class_getInstanceMethod(
        UNUserNotificationCenter.self, NSSelectorFromString(name))
    else { throw .notificationsNotReplaced(method: name) }
    unsafe method_setImplementation(method, unsafeBitCast(function, to: IMP.self))
  }
}
