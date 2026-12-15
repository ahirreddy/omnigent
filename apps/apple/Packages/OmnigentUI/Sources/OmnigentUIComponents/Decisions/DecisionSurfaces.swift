import Foundation
public import Observation
public import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

// One decision surface at a time. A pending request is answered from its inline card while that
// card is on screen, and from the dock otherwise; the dock then shows it as one summary line.

/// Where a pending request's actions are shown.
nonisolated enum DecisionSurface: Hashable, Sendable {
  /// The card inline in the transcript (or a sub-agent group's row).
  case inline
  /// The dock above the composer (or its iPhone sheet).
  case dock
}

/// The one Approve that answers Command-Return, and the surface that shows it.
nonisolated struct DecisionShortcutTarget: Hashable, Sendable {
  let cardID: String
  let surface: DecisionSurface
}

/// An inline card's frame and the part of its scroll view that isn't under a bar (the dock and
/// composer inset the scroll view), in the card's own coordinates.
nonisolated struct InlineDecisionPlacement: Hashable, Sendable {
  var card: CGRect
  var viewport: CGRect
}

/// The inline cards on screen, as the dock and the shortcut need them.
nonisolated struct InlineDecisionVisibility: Hashable, Sendable {
  var onScreen: Set<String> = []
  /// The on-screen cards whose inline surface shows Approve.
  var approvable: Set<String> = []

  /// Whether a card counts as on screen. It enters once half of it (or half the viewport, for a
  /// card taller than that) is visible, and leaves below a fifth, so the dock resizing as a card
  /// crosses the line never makes it flicker. A sliver never counts (``minimumVisible``): over a
  /// short viewport the dock collapsing would scroll the card away and bring it back, without end.
  /// - Parameters:
  ///   - placement: The card and its viewport.
  ///   - wasOnScreen: The card counted as on screen before this change.
  /// - Returns: Whether it is on screen now.
  static func isOnScreen(_ placement: InlineDecisionPlacement, wasOnScreen: Bool) -> Bool {
    let top = placement.viewport.minY
    let bottom = placement.viewport.maxY
    guard bottom > top, placement.card.height > 0 else { return false }
    let visible = min(placement.card.maxY, bottom) - max(placement.card.minY, top)
    guard visible > 0 else { return false }
    let fraction = wasOnScreen ? 0.2 : 0.5
    let sliver = min(placement.card.height, wasOnScreen ? minimumVisible / 4 : minimumVisible)
    return visible >= max(min(placement.card.height, bottom - top) * fraction, sliver)
  }

  /// Points of a card that must show before it counts as on screen: its title and a row of
  /// actions. A quarter as many keep it there.
  static let minimumVisible: CGFloat = 88
}

/// Tracks which inline decision cards are on screen for one conversation. Each card decides for
/// itself as layout places it; the dock reads ``visibility``, which takes the cards' answers
/// once the main thread is back at its run loop. A dock resizing inside the layout pass that
/// placed the cards would move them and be answered again, without that pass ever ending.
@Observable
public final class DecisionSurfaces {
  private(set) var visibility = InlineDecisionVisibility()
  /// The cards' latest answers, which layout may change many times before it is done.
  @ObservationIgnored private var reported = InlineDecisionVisibility()
  @ObservationIgnored private var awaitsLayoutEnd = false

  /// Creates an empty tracker.
  public init() {}

  /// Records whether an inline card is on screen, and whether it shows Approve when it is.
  func report(_ cardID: String, isOnScreen: Bool, showsApprove: Bool) {
    if isOnScreen {
      reported.onScreen.insert(cardID)
    } else {
      reported.onScreen.remove(cardID)
    }
    if isOnScreen, showsApprove {
      reported.approvable.insert(cardID)
    } else {
      reported.approvable.remove(cardID)
    }
    guard reported != visibility, !awaitsLayoutEnd else { return }
    awaitsLayoutEnd = true
    MainRunLoop.perform { [weak self] in
      MainActor.assumeIsolated { self?.layoutEnded() }
    }
  }

  /// Shows the dock what the cards last answered: layout is done placing them.
  func layoutEnded() {
    awaitsLayoutEnd = false
    guard reported != visibility else { return }
    #if DEBUG
      LoopProbe.record(
        "decision visibility", tag: probeTag, "on screen \(reported.onScreen.sorted())")
    #endif
    visibility = reported
  }

  #if DEBUG
    /// A short tag for this conversation in loop reports.
    private var probeTag: Int {
      Int(UInt(bitPattern: ObjectIdentifier(self).hashValue) % 10_000)
    }
  #endif
}

extension NativeViewContext {
  private enum SurfacesKey: NativeContextKey {
    static let defaultValue: DecisionSurfaces? = nil
  }
  /// Coordinates inline and docked requests so only one surface handles each approval.
  public var decisionSurfaces: DecisionSurfaces? {
    get { self[SurfacesKey.self] }
    set { self[SurfacesKey.self] = newValue }
  }

  func decisionApproveShortcut(
    _ target: DecisionShortcutTarget?, on surface: DecisionSurface, owner: CommandReturnOwner?
  ) -> NativeViewContext {
    decisionApproveShortcut(target?.cardID, isLive: owner != .send && target?.surface == surface)
  }
}

/// Compare in the table row’s coordinate system so scrolling needs no re-layout of the card.
final class InlineDecisionReporter: NativeSlot {
  private let cardID: String
  private let showsApprove: Bool
  private let surfaces: DecisionSurfaces?
  private let viewport: TranscriptTableViewport?
  private let observation = NativeObservation()
  private var isOnScreen = false

  init(_ card: NativeView, id: String, showsApprove: Bool, in context: NativeViewContext) {
    cardID = id
    self.showsApprove = showsApprove
    surfaces = context.decisionSurfaces
    viewport = context.transcriptTableViewport
    super.init(frame: .zero)
    content = card
    attachmentDidChange = { [weak self] attached in
      guard let self else { return }
      if attached {
        self.observation.observe { [weak self] in self?.report() }
      } else {
        self.observation.cancel()
        self.publish(false)
      }
    }
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func arrange(in rect: CGRect) {
    super.arrange(in: rect)
    report()
  }

  private func report() {
    guard contentIsAttached, surfaces != nil else { return }
    let visible = viewport?.footer
    var ancestor = contentParent
    while let parent = ancestor {
      if let visible, parent is TranscriptPieceSlot {
        publish(
          InlineDecisionVisibility.isOnScreen(
            .init(card: convert(bounds, to: parent), viewport: visible), wasOnScreen: isOnScreen))
        return
      }
      #if os(macOS)
        let isScroll = parent is NSClipView
      #else
        let isScroll = parent is UIScrollView
      #endif
      if isScroll {
        publish(
          InlineDecisionVisibility.isOnScreen(
            .init(card: convert(bounds, to: parent), viewport: parent.bounds),
            wasOnScreen: isOnScreen))
        return
      }
      ancestor = parent.contentParent
    }
    publish(false)
  }

  private func publish(_ visible: Bool) {
    guard visible != isOnScreen else { return }
    isOnScreen = visible
    surfaces?.report(cardID, isOnScreen: visible, showsApprove: showsApprove)
  }
}
