import Foundation
import Observation
import OmnigentPlatform
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension NativeViewContext {
  var reviewTabID: String? {
    get { self[ReviewTabKey.self] }
    set { self[ReviewTabKey.self] = newValue }
  }

  var reviewMenuSources: ReviewMenuSources? {
    get { self[ReviewSourcesKey.self] }
    set { self[ReviewSourcesKey.self] = newValue }
  }

  private enum ReviewTabKey: NativeContextKey { static let defaultValue: String? = nil }
  private enum ReviewSourcesKey: NativeContextKey {
    static let defaultValue: ReviewMenuSources? = nil
  }
}

/// The selected tab can present its review sheet or its destructive confirmation.
struct ReviewMenuCommand: Equatable, Sendable {
  let owner: ObjectIdentifier
  let reviewID: String
  let count: UInt32
  let canFinish: Bool
  let canDiscard: Bool
  let show: @MainActor @Sendable () -> Void
  let discard: @MainActor @Sendable () -> Void

  func perform(_ target: PaletteTarget) {
    if target == .finishReview, canFinish { show() }
    if target == .discardReview, canDiscard { discard() }
  }

  nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.owner == rhs.owner && lhs.reviewID == rhs.reviewID && lhs.count == rhs.count
      && lhs.canFinish == rhs.canFinish
      && lhs.canDiscard == rhs.canDiscard
  }
}

/// A window's palette sees only commands from controls actually attached to their tab.
@Observable final class ReviewMenuSources {
  private struct Entry {
    weak var owner: ReviewMenuAnchor?
    let tab: String
  }

  @ObservationIgnored private var sources: [Entry] = []
  @ObservationIgnored private var pending = false
  @ObservationIgnored private var stackRevisions: [String: [String?]] = [:]

  func needsStack(tab: String, revision: [String?]) -> Bool {
    guard stackRevisions[tab] != revision else { return false }
    stackRevisions[tab] = revision
    return true
  }

  private var reviews: [String: ReviewMenuCommand] = [:]
  private var menus: [String: PullRequestTabCommands] = [:]

  func review(_ tabID: String?) -> ReviewMenuCommand? {
    guard let tabID else { return nil }
    _ = reviews[tabID]
    return sources.last { $0.tab == tabID && $0.owner?.review != nil }?.owner?.review
  }

  func pullRequest(_ tabID: String?) -> PullRequestTabCommands? {
    guard let tabID else { return nil }
    _ = menus[tabID]
    return sources.last { $0.tab == tabID && $0.owner?.commands != nil }?.owner?.commands
  }

  fileprivate func set(_ anchor: ReviewMenuAnchor, tab: String, attached: Bool) {
    sources.removeAll { $0.owner == nil || $0.owner === anchor }
    if attached { sources.append(Entry(owner: anchor, tab: tab)) }
    guard !pending else { return }
    pending = true
    Task { @MainActor [weak self] in self?.publish() }
  }

  /// Reparenting a control can detach and attach it in the same layout pass.
  private func publish() {
    pending = false
    let visible = Set(sources.map(\.tab))
    stackRevisions = stackRevisions.filter { visible.contains($0.key) }
    var nextReviews: [String: ReviewMenuCommand] = [:]
    var nextMenus: [String: PullRequestTabCommands] = [:]
    for entry in sources {
      if let review = entry.owner?.review { nextReviews[entry.tab] = review }
      if let menu = entry.owner?.commands { nextMenus[entry.tab] = menu }
    }
    if reviews != nextReviews { reviews = nextReviews }
    if menus != nextMenus { menus = nextMenus }
  }
}

final class ReviewMenuAnchor: NativeSlot {
  var onAttach: (@MainActor () -> Void)?
  let review: ReviewMenuCommand?
  let commands: PullRequestTabCommands?

  init(
    _ view: NativeView, review: ReviewMenuCommand? = nil, menu: PullRequestTabCommands? = nil,
    in context: NativeViewContext
  ) {
    self.review = review
    self.commands = menu
    super.init(frame: .zero)
    content = view
    let registry = context.reviewMenuSources
    let tab = context.reviewTabID
    attachmentDidChange = { [weak self, weak registry] attached in
      guard let self else { return }
      if attached { self.onAttach?() }
      if let tab { registry?.set(self, tab: tab, attached: attached) }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
}
