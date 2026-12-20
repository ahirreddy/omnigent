import Foundation
public import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// How the composer lays out: the Mac's card, or the touch bar that iPhone and iPad use (see
/// `docs/composer-sizing.md`). Touch never mentions Escape and keeps Stop in the thumb zone.
nonisolated public enum ComposerLayoutStyle: Hashable, Sendable {
  /// The card: a two-line editor over a row of chips. Esc stops a run.
  case card
  /// A 48 pt bar (+, one line, Mic, Send or Stop) that opens into the editor and one control
  /// row while focused or holding a draft.
  case touch

  /// The platform's style.
  public static var platformDefault: Self {
    #if os(iOS)
      .touch
    #else
      .card
    #endif
  }
}

extension NativeViewContext {
  /// The composer's layout; the playground sets `.touch` to preview the iPhone bar on the Mac.
  public var composerLayoutStyle: ComposerLayoutStyle {
    get { self[ComposerLayoutStyleOption.self] }
    set { self[ComposerLayoutStyleOption.self] = newValue }
  }

  private enum ComposerLayoutStyleOption: NativeContextKey {
    static let defaultValue: ComposerLayoutStyle = .platformDefault
  }
  /// The composer is its window's whole content, as in the floating New Agent panel: the window
  /// is its card, its footer sits apart under a line, and its send chord shows beside Send.
  public var composerFillsWindow: Bool {
    get { self[ComposerFillsWindowOption.self] }
    set { self[ComposerFillsWindowOption.self] = newValue }
  }

  private enum ComposerFillsWindowOption: NativeContextKey {
    static let defaultValue: Bool = false
  }
}

/// Metrics for the touch bar, from the ChatGPT, Claude and Gemini comparison.
enum ComposerBarMetrics {
  /// The idle bar's height: one 44 pt row plus 2 pt above and below.
  static let collapsedVerticalPadding: CGFloat = 2
  static let collapsedHorizontalPadding: CGFloat = 6
  static let openPadding = ContentInsets(top: 6, leading: 10, bottom: 4, trailing: 6)
  /// Space above and below the composer (12 pt on the Mac).
  static let outerPadding: CGFloat = 6
  /// Lines before the editor scrolls.
  static let maxLines = 6
  /// Send and Stop: a 36 pt circle in a 44 pt hit area.
  static let sendCircle: CGFloat = 36
  /// The open row's approval-mode name, so one row fits an iPhone; the model name takes the
  /// row's free width.
  static let modeWidth: CGFloat = 96
}

/// Metrics for the Mac's pill: one 48 pt row (32 pt controls in 8 pt padding) that grows with
/// the text, and a row of plain controls under it.
enum ComposerPillMetrics {
  static let padding: CGFloat = 8
  /// The editor's single line and the buttons share this height.
  static let row: CGFloat = 32
  /// Send and Stop: a 28 pt rounded square in the row's height.
  static let button: CGFloat = 28
  static let buttonRadius: CGFloat = 8
}

extension ComposerLayoutStyle {
  /// Send and Stop's visible size.
  var sendCircle: CGFloat {
    self == .touch ? ComposerBarMetrics.sendCircle : ComposerPillMetrics.button
  }

  /// Send and Stop's hit area.
  var sendTarget: CGFloat {
    self == .touch
      ? max(Theme.Control.target, ComposerBarMetrics.sendCircle) : ComposerPillMetrics.row
  }

  /// Send and Stop's shape: a circle on touch, a rounded square in the Mac's pill.
  var sendCornerRadius: CGFloat {
    self == .touch ? sendCircle / 2 : ComposerPillMetrics.buttonRadius
  }
}

/// Keeps the editor mounted as the controls move below it in a narrow pane.
final class ComposerPillLayout: NativeLayoutView {
  let leading = NativeSlot(frame: .zero)
  let editor = NativeSlot(frame: .zero)
  let trailing = NativeSlot(frame: .zero)
  var spacing: CGFloat = Theme.Spacing.extraSmall
  var usesPill = true
  var minimumEditorHeight: CGFloat = 0

  override init(frame: CGRect) {
    super.init(frame: frame)
    for child in [leading, editor, trailing] { addSubview(child) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    layout(width: limit.width, rect: nil)
  }

  override func arrange(in rect: CGRect) { _ = layout(width: rect.width, rect: rect) }

  private func layout(width proposal: CGFloat?, rect: CGRect?) -> CGSize {
    let left = leading.contentSizeThatFits()
    let right = trailing.contentSizeThatFits()
    let leadingGap = left.width > 0 ? spacing : 0
    let trailingGap = right.width > 0 ? spacing : 0
    let controlWidth = left.width + right.width + leadingGap + trailingGap
    let width = proposal ?? controlWidth + 320
    let stacked = controlWidth > 0 && width - controlWidth < 96
    let editorWidth = max(0, stacked ? width : width - controlWidth)
    let measured = max(minimumEditorHeight, editor.contentSizeThatFits(width: editorWidth).height)
    let padding = usesPill ? Theme.Spacing.small - Theme.Spacing.tiny : 0
    let line = max(usesPill ? ComposerPillMetrics.row : 0, measured + 2 * padding)
    let available = max(0, width - left.width - leadingGap)
    let controls = stacked ? trailing.contentSizeThatFits(width: available) : right
    let height =
      stacked
      ? line + spacing + max(left.height, controls.height) : max(line, left.height, controls.height)
    if let rect {
      let rtl = isLayoutRightToLeft
      let offset = stacked ? 0 : (rtl ? right.width + trailingGap : left.width + leadingGap)
      let editorY = stacked ? 0 : height - line
      let endWidth = min(available, controls.width)
      let rowHeight = max(
        left.height, controls.height, usesPill && !stacked ? ComposerPillMetrics.row : 0)
      let center = rect.maxY - rowHeight / 2
      leading.place(
        in: CGRect(
          x: rtl ? rect.maxX - left.width : rect.minX, y: center - left.height / 2,
          width: left.width, height: left.height))
      trailing.place(
        in: CGRect(
          x: rtl ? rect.minX : rect.maxX - endWidth, y: center - controls.height / 2,
          width: endWidth, height: controls.height))
      editor.place(
        in: CGRect(
          x: rect.minX + offset, y: rect.minY + editorY + (line - measured) / 2,
          width: editorWidth, height: measured))
    }
    return CGSize(width: width, height: height)
  }
}
