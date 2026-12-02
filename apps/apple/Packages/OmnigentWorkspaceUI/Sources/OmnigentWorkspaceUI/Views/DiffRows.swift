import SwiftUI

// The rows of `DiffViewerView`: hunk headers, unified lines and side-by-side cells.

/// The unified diff's line-number gutter: old and new columns, or on a phone-width pane one
/// narrower column (the new number, else the old), which leaves about 60 pt more for code.
enum DiffGutter {
  /// Widths under this get the single column.
  static let compactBelow: CGFloat = 520
  static let width: CGFloat = 44
  static let compactWidth: CGFloat = 32

  static func isCompact(_ width: CGFloat) -> Bool { width > 0 && width < compactBelow }

  /// The numbers shown for `line`: both columns, or the single one.
  static func numbers(_ line: DiffLine, compact: Bool) -> [UInt64?] {
    compact ? [line.newNumber ?? line.oldNumber] : [line.oldNumber, line.newNumber]
  }
}

struct HunkHeaderRow: View {
  let header: String
  let isCurrent: Bool

  @Environment(\.colorScheme) private var scheme

  var body: some View {
    Text(header)
      .font(WorkspaceTheme.gutter)
      .foregroundStyle(.secondary)
      .lineLimit(1)
      .padding(.horizontal, 10)
      .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
      .background(WorkspaceTheme.hunkBackground(scheme))
      .overlay(alignment: .leading) {
        if isCurrent {
          Rectangle().fill(TintShapeStyle.tint).frame(width: 3)
        }
      }
  }
}

/// Display text for a diff line: a trailing carriage return is not drawn.
nonisolated enum DiffText {
  static func display(_ text: String) -> String {
    text.hasSuffix("\r") ? String(text.dropLast()) : text
  }

  static func match(_ offsets: Range<Int>, in display: String) -> Range<String.Index>? {
    TextRange(start: offsets.lowerBound, end: offsets.upperBound).utf16Range(in: display)
  }

}

extension SplitCell {
  func changedRange(in display: String) -> Range<String.Index>? {
    guard let changed, kind != .context else { return nil }
    let limit = display.utf8.count
    return TextRange(start: min(changed.start, limit), end: min(changed.end, limit))
      .utf8Range(in: display)
  }
}
