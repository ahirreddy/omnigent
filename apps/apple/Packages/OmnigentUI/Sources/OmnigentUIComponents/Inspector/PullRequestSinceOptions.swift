import SwiftUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The popover keeps its base and server messages in reading order above the commits.
struct PullRequestSinceOptions {
  enum Row: Equatable {
    case base
    case commit(PullRequestCommitRow)
    case note(String)
    case failure(String)
    case loading

    var label: String {
      switch self {
      case .base: "PR base (all changes)"
      case .commit(let commit):
        [commit.headOf, commit.shortSha, commit.historyTitle].compactMap { $0 }.joined(
          separator: ", ")
      case .note(let text), .failure(let text): text
      case .loading: "Loading commits\u{2026}"
      }
    }

    var isChoice: Bool {
      switch self {
      case .base, .commit: true
      default: false
      }
    }

    func choose(_ select: (String?) -> Void) {
      switch self {
      case .base: select(nil)
      case .commit(let commit): select(commit.sha)
      default: break
      }
    }

    func isCurrent(_ selected: String?) -> Bool {
      switch self {
      case .base: selected == nil
      case .commit(let commit): commit.sha == selected
      default: false
      }
    }
  }

  let state: PullRequestChangesSinceState
  private let prefix: [Row]

  init(_ state: PullRequestChangesSinceState) {
    self.state = state
    var items: [Row] = [.base]
    if let note = state.limitNote { items.append(.note(note)) }
    if let error = state.error { items.append(.failure("\(error) Open this list again to retry.")) }
    if state.isLoading && state.commits.isEmpty { items.append(.loading) }
    prefix = items
  }

  var count: Int { prefix.count + state.commits.count }

  var wrappingRows: IndexSet {
    IndexSet(
      prefix.indices.filter { index in
        switch prefix[index] {
        case .note, .failure: true
        default: false
        }
      })
  }

  subscript(index: Int) -> Row {
    index < prefix.count ? prefix[index] : .commit(state.commits[index - prefix.count])
  }

  func size(for proposal: ProposedViewSize, style: Style) -> CGSize {
    let width = max(280, min(420, proposal.width ?? 360))
    let notes = prefix.reduce(CGFloat.zero) { $0 + style.height(of: $1, width: width) }
    return CGSize(
      width: width, height: min(320, notes + CGFloat(state.commits.count) * style.rowHeight))
  }

  struct Style: Equatable {
    let font: PlatformFont
    let caption: PlatformFont
    let text: PlatformColor
    let secondary: PlatformColor
    let failure: PlatformColor
    let tint: PlatformColor

    init(_ environment: EnvironmentValues) {
      #if os(iOS)
        let traits = UITraitCollection(
          preferredContentSizeCategory: UIContentSizeCategory(environment.dynamicTypeSize))
        font = .preferredFont(forTextStyle: .callout, compatibleWith: traits)
        caption = .preferredFont(forTextStyle: .caption1, compatibleWith: traits)
      #else
        font = .preferredFont(forTextStyle: .callout)
        caption = .preferredFont(forTextStyle: .caption1)
      #endif
      text = PlatformColor(ThemeColor.primary.resolve(in: environment))
      secondary = PlatformColor(ThemeColor.secondary.resolve(in: environment))
      failure = PlatformColor(Theme.failure.resolve(in: environment))
      tint = PlatformColor(ThemeColor.controlTint.resolve(in: environment))
    }

    var rowHeight: CGFloat {
      let height =
        ceil(font.ascender - font.descender + font.leading) + Theme.Spacing.extraSmall * 2
      #if os(iOS)
        return max(44, height)
      #else
        return height
      #endif
    }

    func height(of row: Row, width: CGFloat) -> CGFloat {
      switch row {
      case .failure, .note:
        let size = CGSize(
          width: max(1, width - Theme.Spacing.small * 2), height: .greatestFiniteMagnitude)
        let bounds = title(for: row).boundingRect(
          with: size, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        return ceil(bounds.height) + Theme.Spacing.extraSmall * 2
      default: return rowHeight
      }
    }

    func title(for row: Row) -> NSAttributedString {
      func string(_ value: String, font: PlatformFont, color: PlatformColor) -> NSAttributedString {
        NSAttributedString(string: value, attributes: [.font: font, .foregroundColor: color])
      }
      switch row {
      case .commit(let commit):
        let result = NSMutableAttributedString(string: "")
        if let headOf = commit.headOf {
          result.append(
            NSAttributedString(
              string: " \(headOf) ",
              attributes: [
                .font: caption, .foregroundColor: PlatformColor.white, .backgroundColor: tint,
              ]))
          result.append(string("  ", font: caption, color: secondary))
        }
        let mono = PlatformFont.monospacedSystemFont(ofSize: caption.pointSize, weight: .regular)
        result.append(string(commit.shortSha + "  ", font: mono, color: secondary))
        result.append(string(commit.historyTitle, font: font, color: text))
        return result
      case .base: return string(row.label, font: font, color: text)
      case .failure: return string(row.label, font: caption, color: failure)
      case .loading, .note: return string(row.label, font: caption, color: secondary)
      }
    }
  }
}
