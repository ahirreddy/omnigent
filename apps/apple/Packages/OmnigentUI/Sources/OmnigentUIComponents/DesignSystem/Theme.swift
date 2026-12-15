import OmnigentPlatform
import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The layout width class. On iOS it follows the horizontal size class; on macOS, the
/// container width (narrow windows and the compact gallery previews use `.compact`).
nonisolated public enum LayoutWidth: Hashable, Sendable {
  /// iPhone, Duo folded, slide-over and narrow Mac windows.
  case compact
  /// iPad, Duo unfolded and Mac.
  case regular
}

/// Layout metrics and semantic styles for the components. Colors come from the system (so they
/// follow light, dark and increased contrast) or from ``DesignTokens`` where the web UI defines
/// them.
enum Theme {
  enum Spacing {
    static let tiny: CGFloat = 2
    static let extraSmall: CGFloat = 4
    static let small: CGFloat = 8
    static let medium: CGFloat = 12
    static let large: CGFloat = 16
    static let extraLarge: CGFloat = 24
    static let section: CGFloat = 32
    static let paragraph = large
    static let row = extraLarge
    static let card = large
    static let gutter = extraLarge
    static let compactGutter = medium
    static func chatGutter(_ layoutWidth: LayoutWidth, hasHinge: Bool) -> CGFloat {
      if layoutWidth == .compact { return hasHinge ? small : compactGutter }
      return hasHinge ? large : gutter
    }

    static func bubbleHorizontal(hasHinge: Bool) -> CGFloat { hasHinge ? medium : large }

    /// Above and below a user bubble's text.
    static let bubbleVertical: CGFloat = 10
  }

  enum Radius {
    static let small: CGFloat = 8
    static let medium: CGFloat = DesignTokens.radius
    static let large: CGFloat = 16
    static let bubble: CGFloat = 20
    static let composer: CGFloat = 24
  }

  /// The readable column width of the transcript.
  static let transcriptWidth: CGFloat = 736
  static let inboxWidth: CGFloat = 880
  static let userMessageWidth: CGFloat = 516

  enum Typography {
    /// The composer's text size, its own: the transcript's body comes from ``TypeRamp``.
    #if os(macOS)
      static let proseSize: CGFloat = 15
    #else
      static let proseSize: CGFloat = 17
    #endif
    /// The composer's extra leading; the transcript uses ``TypeRamp`` line heights.
    static var code: NativeFont { Theme.codeFont }
    static let leading: CGFloat = 5
    static let editorLineHeight = proseSize + leading
    static let title = NativeFont.systemFont(
      ofSize: NativeFont.preferredFont(forTextStyle: .title2).pointSize, weight: .semibold)
    static let label = NativeFont.systemFont(
      ofSize: NativeFont.preferredFont(forTextStyle: .callout).pointSize, weight: .medium)
    static let section = NativeFont.systemFont(
      ofSize: NativeFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .medium)
  }

  enum Control {
    #if os(macOS)
      static let target: CGFloat = 28
      static let send: CGFloat = 34
      static let sidebarRow: CGFloat = 32
    #else
      static let target: CGFloat = 44
      static let send: CGFloat = 44
      static let sidebarRow: CGFloat = 44
    #endif
    static let compactModelWidth: CGFloat = 130
    static let modelWidth: CGFloat = 220
    static let serverNameWidth: CGFloat = 130
    static let icon: CGFloat = 16
    static let mascot: CGFloat = 44
    static let dockHeight: CGFloat = 320
    static let compactDockHeight: CGFloat = 240
  }

  /// Per-control durations are zero when the user or tests disable motion.
  enum Motion {
    static let disabledKey = "OmnigentDisableAnimations"
    static var isEnabled = !UserDefaults.standard.bool(forKey: disabledKey)
    static var feedback: TimeInterval { isEnabled ? 0.16 : 0 }
    static var disclosure: TimeInterval { isEnabled ? 0.2 : 0 }
  }

  /// The views' timed pauses: debounces, settle delays, pacing, how long a flash or a notice
  /// stays. Every one passes through ``pause(_:)``, so a test that waits on one can shorten them
  /// all for its duration.
  enum Timing {
    /// Multiplies every pause; 1 in the app, 0 for none.
    static var scale: Double = 1
    /// Posted as a pause begins, with its length in seconds under ``secondsKey``, when the
    /// process was launched with `-OmnigentReportsPauses YES`: a test's wait then waits it out.
    static let pauseBegan = Notification.Name("OmnigentPauseBegan")
    static let secondsKey = "seconds"
    private static let reportsPauses = UserDefaults.standard.bool(forKey: "OmnigentReportsPauses")

    /// `duration`, scaled.
    /// - Parameter duration: The pause the app takes.
    /// - Returns: The pause to take now.
    static func pause(_ duration: Duration) -> Duration {
      let scaled = scale == 1 ? duration : duration * max(0, scale)
      if reportsPauses {
        let (seconds, attoseconds) = scaled.components
        let length = Double(seconds) + Double(attoseconds) / 1e18
        NotificationCenter.default.post(
          name: pauseBegan, object: nil, userInfo: [secondsKey: length])
      }
      return scaled
    }
  }

  static var codeFont: NativeFont { CodeTypography.shared.nativeFont(size: 12) }
  static var codeBackground: NativeColor { NativeColor.secondaryText.applyingOpacity(0.1) }

  // Brand colors come from the environment's `OmnigentTheme`; these resolve at render time.
  // Emphasis discipline: the accent is for the one primary action on a screen and the brand
  // accent for "needs you". Everything else is neutral or a labelled status color.
  static let accent = ThemeColor.accent
  /// "Needs you": the brand accent, kept legible on every surface (``ThemeColor/attention``).
  static let brandAccent = ThemeColor.attention
  static let userBubble = ThemeColor.userBubble
  static let running = ThemeColor.running
  /// "Needs response" and other things waiting on the user: the brand accent, as the web.
  static let attention = ThemeColor.attention
  static let warning = ThemeColor.warning
  static let success = ThemeColor.success
  static let info = ThemeColor.info
  static let failure = ThemeColor.failure
  /// Unread is not "needs you": a calm status blue, never the brand accent.
  static let unread = ThemeColor.info
  /// A selected row: the softened theme selection.
  static let selection = ThemeColor.rowSelection
  /// A focused field's border.
  static let focus = ThemeColor.focus
  static let link = ThemeColor.link
  static let secondary = ThemeColor.secondary
  /// Secondary text that keeps WCAG AA on sidebars and selected rows.
  static let mutedText = ThemeColor.mutedText

  static func lineCount(_ text: String, upTo limit: Int = .max) -> Int {
    guard limit > 1 else { return 1 }
    var count = 1
    for byte in text.utf8 where byte == UInt8(ascii: "\n") {
      count += 1
      if count == limit { break }
    }
    return count
  }

  static func relativeDate(_ date: Date, now: Date) -> String {
    let calendar = Calendar.current
    if calendar.isDate(date, inSameDayAs: now) {
      return date.formatted(date: .omitted, time: .shortened)
    }
    let formatter = DateFormatter()
    formatter.calendar = calendar
    formatter.timeZone = calendar.timeZone
    // A weekday means the past week; a date ahead of the clock needs its full date.
    if let days = calendar.dateComponents([.day], from: date, to: now).day, (0..<7).contains(days) {
      formatter.setLocalizedDateFormatFromTemplate("EEE")
    } else {
      formatter.setLocalizedDateFormatFromTemplate("MMMd")
    }
    return formatter.string(from: date)
  }
}
