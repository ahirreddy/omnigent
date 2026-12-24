public import CoreGraphics
import Foundation
public import OmnigentCoreFFI

/// Where the remote viewport sits in a view (the core's `remoteViewportPlacement`: letterboxed,
/// scaled to fit, centered), and the mapping between view points (top-left origin) and the
/// viewport's CSS pixels. The device pixel ratio changes the video's pixel size, never CSS
/// coordinates.
nonisolated public struct RemoteViewportGeometry: Hashable, Sendable {
  /// The viewport.
  public var viewport: RemoteViewport
  /// The rectangle the page occupies in the view.
  public var contentRect: CGRect
  /// View points per CSS pixel.
  public var scale: Double

  /// Fits `viewport` into a view; `nil` for an empty view or viewport.
  /// - Parameters:
  ///   - viewport: The remote viewport.
  ///   - bounds: The view size.
  public init?(viewport: RemoteViewport, bounds: CGSize) {
    guard
      let placement = remoteViewportPlacement(
        viewport: viewport, viewWidth: bounds.width, viewHeight: bounds.height)
    else { return nil }
    self.viewport = viewport
    scale = placement.scale
    contentRect = CGRect(
      x: placement.x, y: placement.y, width: placement.width, height: placement.height)
  }

  /// The viewport implied by a video picture when the host has not reported one.
  /// - Parameters:
  ///   - videoSize: Decoded size in video pixels.
  ///   - deviceScale: The DPR the host encodes at.
  /// - Returns: The viewport.
  public static func viewport(videoSize: CGSize, deviceScale: Double = 1) -> RemoteViewport {
    let ratio = deviceScale > 0 && deviceScale.isFinite ? deviceScale : 1
    return RemoteViewport(
      width: wholePixels(videoSize.width / ratio), height: wholePixels(videoSize.height / ratio),
      dpr: ratio)
  }

  /// `length` as whole pixels, zero when it is not a number.
  private static func wholePixels(_ length: Double) -> UInt32 {
    guard !length.isNaN else { return 0 }
    return UInt32(min(max(length.rounded(), 0), Double(UInt32.max)))
  }

  /// The CSS point under a view point.
  /// - Parameters:
  ///   - point: View point, top-left origin.
  ///   - clamped: Clamp to the viewport instead of returning `nil` outside it (drags, releases).
  /// - Returns: CSS pixels, or `nil` when outside and not clamped.
  public func cssPoint(for point: CGPoint, clamped: Bool = false) -> CGPoint? {
    let cssX = (point.x - contentRect.minX) / scale
    let cssY = (point.y - contentRect.minY) / scale
    let width = Double(viewport.width)
    let height = Double(viewport.height)
    if clamped {
      func inside(_ value: Double, _ length: Double) -> Double {
        value.isNaN ? 0 : min(max(value, 0), length - 1)
      }
      return CGPoint(x: inside(cssX, width), y: inside(cssY, height))
    }
    guard cssX >= 0, cssY >= 0, cssX < width, cssY < height else { return nil }
    return CGPoint(x: cssX, y: cssY)
  }

  /// The view point showing a CSS point.
  /// - Parameter point: CSS pixels.
  /// - Returns: View point, top-left origin.
  public func viewPoint(for point: CGPoint) -> CGPoint {
    CGPoint(x: contentRect.minX + point.x * scale, y: contentRect.minY + point.y * scale)
  }

  /// A view-space distance in CSS pixels (scroll deltas).
  /// - Parameter points: Distance in view points.
  /// - Returns: Distance in CSS pixels.
  public func cssLength(_ points: Double) -> Double {
    points / scale
  }
}

/// Client-side zoom and pan of the remote video (design doc section 16.3). The zoomed page is the
/// fit rectangle scaled by `scale` and moved by `offset`; input maps through the same transform
/// (`apply(to:)`), so a tap lands on the pixel under the finger at any zoom. The stream itself
/// never changes.
nonisolated public struct RemoteZoomState: Hashable, Sendable {
  /// The largest zoom.
  public static let maxScale = 5.0
  /// The zoom a double tap goes to.
  public static let doubleTapScale = 2.5

  /// Zoom relative to the fit; 1 is the whole page. Briefly outside 1…`maxScale` while a pinch
  /// rubber-bands.
  public private(set) var scale = 1.0
  /// The zoomed page's origin minus the fit rectangle's origin, in view points.
  public private(set) var offset = CGPoint.zero

  /// No zoom.
  public init() {}

  /// Whether the page is magnified.
  public var isZoomed: Bool { scale > 1.001 }

  /// The zoomed page's rectangle in the view.
  /// - Parameter fit: The page's unzoomed (letterboxed) rectangle.
  /// - Returns: The rectangle.
  public func contentRect(fit: CGRect) -> CGRect {
    CGRect(
      x: fit.minX + offset.x, y: fit.minY + offset.y, width: fit.width * scale,
      height: fit.height * scale)
  }

  /// The geometry with this zoom applied; its point and length mappings include the zoom.
  /// - Parameter geometry: The unzoomed fit.
  /// - Returns: The zoomed geometry.
  public func apply(to geometry: RemoteViewportGeometry) -> RemoteViewportGeometry {
    var zoomed = geometry
    zoomed.contentRect = contentRect(fit: geometry.contentRect)
    zoomed.scale = geometry.scale * scale
    return zoomed
  }

  /// Zooms by `factor` keeping the page point under `anchor` fixed.
  /// - Parameters:
  ///   - factor: The relative change (a pinch's scale since its last change).
  ///   - anchor: The view point that stays put (the pinch centroid).
  ///   - fit: The unzoomed page rectangle.
  ///   - bounds: The view size.
  ///   - elastic: Rubber-band beyond the limits (during a pinch) instead of clamping.
  public mutating func zoom(
    by factor: Double, anchor: CGPoint, fit: CGRect, bounds: CGSize, elastic: Bool = false
  ) {
    guard factor.isFinite, factor > 0, anchor.x.isFinite, anchor.y.isFinite else { return }
    let wanted =
      elastic ? Self.resisted(scale * factor) : min(max(scale * factor, 1), Self.maxScale)
    let rect = contentRect(fit: fit)
    let ratio = wanted / scale
    let origin = CGPoint(
      x: anchor.x - (anchor.x - rect.minX) * ratio, y: anchor.y - (anchor.y - rect.minY) * ratio)
    scale = wanted
    offset = CGPoint(x: origin.x - fit.minX, y: origin.y - fit.minY)
    if !elastic { clamp(fit: fit, bounds: bounds) }
  }

  /// Ends a pinch: back within 1…`maxScale` and inside the view.
  /// - Parameters:
  ///   - anchor: The last pinch centroid.
  ///   - fit: The unzoomed page rectangle.
  ///   - bounds: The view size.
  public mutating func settle(anchor: CGPoint, fit: CGRect, bounds: CGSize) {
    if scale <= 1 {
      self = Self()
      return
    }
    zoom(by: 1, anchor: anchor, fit: fit, bounds: bounds)
  }

  /// Pans the zoomed page; the part it cannot move (at an edge, or unzoomed) is returned so
  /// the caller scrolls the page with it, as Safari chains the visual and layout viewports.
  /// - Parameters:
  ///   - delta: The finger's movement in view points.
  ///   - fit: The unzoomed page rectangle.
  ///   - bounds: The view size.
  /// - Returns: The movement left over, in view points.
  public mutating func pan(by delta: CGPoint, fit: CGRect, bounds: CGSize) -> CGPoint {
    let before = offset
    offset = CGPoint(x: offset.x + delta.x, y: offset.y + delta.y)
    clamp(fit: fit, bounds: bounds)
    return CGPoint(x: delta.x - (offset.x - before.x), y: delta.y - (offset.y - before.y))
  }

  /// A double tap: back to the whole page when zoomed, else `doubleTapScale` at the tap.
  /// - Parameters:
  ///   - point: The tap.
  ///   - fit: The unzoomed page rectangle.
  ///   - bounds: The view size.
  public mutating func toggle(at point: CGPoint, fit: CGRect, bounds: CGSize) {
    if isZoomed {
      self = Self()
    } else {
      zoom(by: Self.doubleTapScale, anchor: point, fit: fit, bounds: bounds)
    }
  }

  /// Keeps the zoomed page covering the view, or centred on an axis where it is smaller.
  /// - Parameters:
  ///   - fit: The unzoomed page rectangle.
  ///   - bounds: The view size.
  public mutating func clamp(fit: CGRect, bounds: CGSize) {
    let rect = contentRect(fit: fit)
    func axis(_ origin: Double, _ length: Double, _ available: Double) -> Double {
      length <= available ? (available - length) / 2 : min(max(origin, available - length), 0)
    }
    let left = axis(rect.minX, rect.width, bounds.width)
    let top = axis(rect.minY, rect.height, bounds.height)
    offset = CGPoint(x: left - fit.minX, y: top - fit.minY)
  }

  /// Scale beyond the limits with resistance, as `UIScrollView` bounces a pinch.
  private static func resisted(_ scale: Double) -> Double {
    if scale < 1 { return max(0.5, 1 - (1 - scale) * 0.3) }
    if scale > maxScale { return min(maxScale + (scale - maxScale) * 0.3, maxScale * 2) }
    return scale
  }
}

/// Where a touch on the page should go.
nonisolated public enum RemoteTouchRegions {
  /// The width of a classic scroll bar in CSS px (Chromium on Linux and Windows).
  public static let scrollBarWidth = 16.0
  /// The smallest touch target, in view points.
  public static let minimumTarget = 22.0

  /// Whether a CSS point is on the page's own scroll bar, so a drag that starts there should
  /// grab the thumb (a mouse drag) instead of scrolling.
  /// - Parameters:
  ///   - point: CSS px.
  ///   - viewport: The remote viewport.
  ///   - pointsPerCSS: View points per CSS px (the zoomed geometry's scale).
  ///   - scroll: The page's scroll metrics, when reported: a bar exists only on a scrolling axis.
  /// - Returns: Whether the point is on a scroll bar.
  public static func isOnScrollBar(
    css point: CGPoint, viewport: RemoteViewport, pointsPerCSS: Double,
    scroll: RemoteScrollMetrics?
  ) -> Bool {
    let band = max(scrollBarWidth, minimumTarget / max(pointsPerCSS, 0.01))
    let vertical = scroll.map { $0.contentHeight > $0.viewportHeight + 1 } ?? true
    let horizontal = scroll.map { $0.contentWidth > $0.viewportWidth + 1 } ?? false
    return (vertical && point.x >= Double(viewport.width) - band)
      || (horizontal && point.y >= Double(viewport.height) - band)
  }
}

/// Scrolling a remote page from touch with `UIScrollView`'s feel (design doc section 16.4):
/// momentum computed here and sent as wheel deltas, rubber-banding at the page's edges, and the
/// scroll indicator. Pure values with time passed in, so they are unit-testable.
nonisolated public enum RemoteScrollPhysics {
  /// `UIScrollView.DecelerationRate.normal`: velocity kept per millisecond.
  public static let decelerationRate = 0.998
  /// Momentum stops below this speed, in points per second.
  public static let stopSpeed = 12.0
  /// `UIScrollView`'s rubber-band constant.
  public static let rubberBandConstant = 0.55

  /// How far content follows a finger dragged `offset` past an edge.
  /// - Parameters:
  ///   - offset: The finger's distance past the edge.
  ///   - dimension: The view's length on that axis.
  /// - Returns: The visible displacement, always less than `dimension`.
  public static func rubberBand(_ offset: Double, dimension: Double) -> Double {
    guard dimension > 0 else { return 0 }
    let magnitude = (1 - 1 / (abs(offset) * rubberBandConstant / dimension + 1)) * dimension
    return offset < 0 ? -magnitude : magnitude
  }

  /// A displacement after a rubber band is let go, `elapsed` seconds into springing back.
  /// - Parameters:
  ///   - displacement: Where it was let go.
  ///   - elapsed: Seconds since.
  /// - Returns: The displacement now; 0 once settled.
  public static func springBack(_ displacement: Double, elapsed: Double) -> Double {
    let remaining = displacement * exp(-elapsed * 14)
    return abs(remaining) < 0.5 ? 0 : remaining
  }

  /// Whether the page can scroll further in the direction content would move for a finger
  /// moving by `delta` (positive y: the finger moves down, revealing content above).
  /// - Parameters:
  ///   - delta: The finger's movement.
  ///   - metrics: The page's latest scroll metrics; `nil` assumes it can.
  /// - Returns: Per axis, whether the page can take the movement.
  public static func canScroll(by delta: CGPoint, metrics: RemoteScrollMetrics?) -> (
    x: Bool, y: Bool
  ) {
    guard let metrics else { return (true, true) }
    let maxX = max(0, metrics.contentWidth - metrics.viewportWidth)
    let maxY = max(0, metrics.contentHeight - metrics.viewportHeight)
    let horizontal =
      delta.x > 0 ? metrics.x > 0.5 : (delta.x < 0 ? metrics.x < maxX - 0.5 : true)
    let vertical = delta.y > 0 ? metrics.y > 0.5 : (delta.y < 0 ? metrics.y < maxY - 0.5 : true)
    return (horizontal, vertical)
  }
}

/// Momentum after a fling, decaying like `UIScrollView`'s.
nonisolated public struct RemoteMomentum: Hashable, Sendable {
  /// Velocity in points per second (the finger's: positive y moves content down).
  public private(set) var velocity: CGPoint

  /// Starts momentum.
  /// - Parameter velocity: The pan's velocity at release, points per second.
  public init(velocity: CGPoint) {
    self.velocity = velocity
  }

  /// Whether it has stopped.
  public var isFinished: Bool {
    hypot(velocity.x, velocity.y) < RemoteScrollPhysics.stopSpeed
  }

  /// Advances by `dt` seconds and returns the distance travelled in that time (the exact
  /// integral of the exponential decay).
  /// - Parameter interval: Seconds since the last step.
  /// - Returns: The displacement, points.
  public mutating func step(_ interval: Double) -> CGPoint {
    guard interval > 0, !isFinished else { return .zero }
    let rate = RemoteScrollPhysics.decelerationRate
    let decay = pow(rate, interval * 1000)
    // ∫ v·rate^(1000t) dt over the interval = v·(decay − 1) / (1000·ln rate).
    let factor = (decay - 1) / (1000 * log(rate))
    let moved = CGPoint(x: velocity.x * factor, y: velocity.y * factor)
    velocity = CGPoint(x: velocity.x * decay, y: velocity.y * decay)
    return moved
  }

  /// Stops one axis (it reached an edge).
  /// - Parameter vertical: The axis.
  public mutating func stop(vertical: Bool) {
    velocity = vertical ? CGPoint(x: velocity.x, y: 0) : CGPoint(x: 0, y: velocity.y)
  }
}

/// The vertical scroll indicator drawn over a mobile page (whose own scroll bars are hidden
/// overlay bars), and scrubbing by dragging it.
nonisolated public struct RemoteScrollIndicator: Hashable, Sendable {
  /// The indicator's width, points.
  public static let width = 5.0
  /// Its distance from the edge, points.
  public static let inset = 3.0
  /// The shortest thumb, points.
  public static let minimumLength = 36.0
  /// How far beside the thumb a touch still grabs it, points.
  public static let grabSlop = 20.0

  /// The thumb in view points, or `nil` when the page does not scroll vertically.
  public let thumb: CGRect
  /// The track the thumb moves along.
  public let track: CGRect

  /// The indicator for a page shown in `content` (the page's rectangle in the view).
  /// - Parameters:
  ///   - metrics: The page's scroll metrics.
  ///   - content: The page's rectangle in the view, points.
  public init?(metrics: RemoteScrollMetrics, content: CGRect) {
    let scrollable = metrics.contentHeight - metrics.viewportHeight
    guard scrollable > 1, scrollable.isFinite, metrics.contentHeight.isFinite,
      metrics.viewportHeight.isFinite, content.height > Self.minimumLength * 2
    else { return nil }
    let track = CGRect(
      x: content.maxX - Self.width - Self.inset, y: content.minY + Self.inset, width: Self.width,
      height: content.height - 2 * Self.inset)
    let length = max(
      Self.minimumLength, track.height * (metrics.viewportHeight / metrics.contentHeight))
    let progress = metrics.y.isNaN ? 0 : min(max(metrics.y / scrollable, 0), 1)
    self.track = track
    thumb = CGRect(
      x: track.minX, y: track.minY + (track.height - length) * progress, width: Self.width,
      height: length)
  }

  /// Whether a touch at `point` grabs the thumb.
  /// - Parameter point: View points.
  /// - Returns: Whether it is on (or just beside) the thumb.
  public func grabs(_ point: CGPoint) -> Bool {
    thumb.insetBy(dx: -Self.grabSlop, dy: -Self.grabSlop / 2).contains(point)
  }

  /// The page's vertical scroll offset that puts the thumb's centre at `y`.
  /// - Parameters:
  ///   - center: The thumb centre's view y.
  ///   - metrics: The page's scroll metrics.
  /// - Returns: The scroll offset, CSS px.
  public func scrollOffset(thumbCenterY center: Double, metrics: RemoteScrollMetrics) -> Double {
    let travel = track.height - thumb.height
    guard travel > 0 else { return metrics.y }
    let progress = min(max((center - thumb.height / 2 - track.minY) / travel, 0), 1)
    return progress * (metrics.contentHeight - metrics.viewportHeight)
  }
}
