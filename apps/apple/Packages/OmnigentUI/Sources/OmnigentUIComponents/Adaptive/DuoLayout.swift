public import SwiftUI

/// Two-pane container for foldable iPhones. On iOS 27.1+ it is an `ArrangementView`, which the
/// system lays out across the hinge when unfolded and stacks when folded; elsewhere it falls
/// back to showing only the primary pane.
public struct DuoLayout<Primary: View, Secondary: View>: View {
  private let primary: Primary
  private let secondary: Secondary

  /// Creates the layout.
  /// - Parameters:
  ///   - primary: The leading (or top, when folded) pane.
  ///   - secondary: The trailing pane, shown across the hinge when unfolded.
  public init(@ViewBuilder primary: () -> Primary, @ViewBuilder secondary: () -> Secondary) {
    self.primary = primary()
    self.secondary = secondary()
  }

  /// The arrangement.
  public var body: some View {
    #if os(iOS)
      if #available(iOS 27.1, *) {
        HingeAwareArrangement(primary: primary, secondary: secondary)
      } else {
        primary
      }
    #else
      primary
    #endif
  }
}

/// Fold state of the device hinge, from `onHingeChange`.
nonisolated public enum HingePosture: Equatable, Sendable {
  /// The device has no hinge, or the OS does not report it.
  case unavailable
  /// Folded shut.
  case closed
  /// Partly open, for example tent or laptop posture.
  case partiallyOpen
  /// Flat.
  case fullyOpen
}

extension EnvironmentValues {
  /// The hinge posture of the display hosting this view.
  @Entry public var hingePosture: HingePosture = .unavailable
}

#if os(iOS)
  extension View {
    /// Makes the window's hinge posture available to its layout and appearance preferences.
    @ViewBuilder public func trackingHingePosture() -> some View {
      if #available(iOS 27.1, *) {
        modifier(HingePostureReader())
      } else {
        self
      }
    }
  }

  @available(iOS 27.1, *)
  private struct HingePostureReader: ViewModifier {
    @State private var posture: HingePosture = .unavailable

    func body(content: Content) -> some View {
      content.environment(\.hingePosture, posture)
        .onHingeChange { _, context in
          // Switching displays can briefly detach the view from its hinge.
          let next = HingePosture(context.hinge)
          if next != .unavailable { posture = next }
        }
    }
  }

  @available(iOS 27.1, *)
  private struct HingeAwareArrangement<Primary: View, Secondary: View>: View {
    let primary: Primary
    let secondary: Secondary

    var body: some View {
      ArrangementView {
        primary
      } secondary: {
        secondary
      }
      .arrangementViewStyle(.automatic)
      .trackingHingePosture()
    }
  }

  @available(iOS 27.1, *)
  extension HingePosture {
    init(_ hinge: DeviceHinge?) {
      guard let hinge else {
        self = .unavailable
        return
      }
      switch hinge.status {
      case .closed: self = .closed
      case .partiallyOpen: self = .partiallyOpen
      case .fullyOpen: self = .fullyOpen
      default: self = .unavailable
      }
    }
  }

  @available(iOS 27.1, *)
  extension View {
    /// Insets content so it stays clear of the hinge (`ReservedRegion.Kind.division`).
    /// - Returns: The inset view.
    public func avoidingHinge() -> some View {
      modifier(HingeAvoidingModifier())
    }
  }

  @available(iOS 27.1, *)
  extension GeometryProxy {
    /// An unfolded fold's hinge when it divides the view side by side, in local coordinates.
    /// - Returns: The hinge's frame, or `nil` when there is none or it runs across the view.
    nonisolated public func sideBySideHinge() -> CGRect? {
      reservedRegions(kind: .division)
        .first { $0.isActive && $0.frame.height > $0.frame.width }?.frame
    }
  }

  @available(iOS 27.1, *)
  private struct HingeAvoidingModifier: ViewModifier {
    func body(content: Content) -> some View {
      GeometryReader { proxy in
        let margins = proxy.reservedRegions(kind: .division)
          .filter(\.isActive)
          .reduce(into: EdgeInsets()) { result, region in
            result.top = max(result.top, region.margins.top)
            result.leading = max(result.leading, region.margins.leading)
            result.bottom = max(result.bottom, region.margins.bottom)
            result.trailing = max(result.trailing, region.margins.trailing)
          }
        content
          .padding(margins)
          .frame(width: proxy.size.width, height: proxy.size.height)
      }
    }
  }
#endif
