public import SwiftUI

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

extension EnvironmentValues {
  /// The composer's layout; the playground sets `.touch` to preview the iPhone bar on the Mac.
  @Entry public var composerLayoutStyle: ComposerLayoutStyle = .platformDefault
  /// The composer is its window's whole content, as in the floating New Agent panel: the window
  /// is its card, its footer sits apart under a line, and its send chord shows beside Send.
  @Entry public var composerFillsWindow = false
}

/// Metrics for the touch bar, from the ChatGPT, Claude and Gemini comparison.
enum ComposerBarMetrics {
  /// The idle bar's height: one 44 pt row plus 2 pt above and below.
  static let collapsedVerticalPadding: CGFloat = 2
  static let collapsedHorizontalPadding: CGFloat = 6
  static let openPadding = EdgeInsets(top: 6, leading: 10, bottom: 4, trailing: 6)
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
  var sendShape: RoundedRectangle {
    self == .touch
      ? RoundedRectangle(cornerRadius: sendCircle / 2, style: .circular)
      : RoundedRectangle(cornerRadius: ComposerPillMetrics.buttonRadius, style: .continuous)
  }
}

/// Keeps the editor mounted as the controls move below it in a narrow pane.
struct ComposerPillLayout: Layout {
  let spacing: CGFloat
  private let minimumEditorWidth: CGFloat = 96

  private func frames(width: CGFloat?, subviews: Subviews) -> [CGRect] {
    guard subviews.count == 3 else { return [] }
    let add = subviews[0].sizeThatFits(.unspecified)
    let actions = subviews[2].sizeThatFits(.unspecified)
    let controlWidth = add.width + actions.width + 2 * spacing
    let width = width ?? controlWidth + 320
    let stacked = width - controlWidth < minimumEditorWidth
    let editorWidth = max(0, stacked ? width : width - controlWidth)
    let editor = subviews[1].sizeThatFits(ProposedViewSize(width: editorWidth, height: nil))
    let available = max(0, width - add.width - spacing)
    let trailing =
      stacked
      ? subviews[2].sizeThatFits(ProposedViewSize(width: available, height: nil)) : actions
    let height =
      stacked
      ? editor.height + spacing + max(add.height, trailing.height)
      : max(editor.height, add.height, trailing.height)
    return [
      CGRect(origin: CGPoint(x: 0, y: height - add.height), size: add),
      CGRect(
        x: stacked ? 0 : add.width + spacing, y: stacked ? 0 : height - editor.height,
        width: editorWidth, height: editor.height),
      CGRect(
        origin: CGPoint(x: width - trailing.width, y: height - trailing.height), size: trailing),
    ]
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let items = frames(width: proposal.width, subviews: subviews)
    return CGSize(
      width: proposal.width ?? items.last?.maxX ?? 0, height: items.map(\.maxY).max() ?? 0)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    for (view, frame) in zip(subviews, frames(width: bounds.width, subviews: subviews)) {
      view.place(
        at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
        proposal: ProposedViewSize(frame.size))
    }
  }
}
