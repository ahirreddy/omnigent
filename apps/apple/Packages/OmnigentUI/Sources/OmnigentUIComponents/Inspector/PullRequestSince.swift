import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct PullRequestSinceOptions {
  nonisolated enum Row: Hashable {
    case base
    case commit(PullRequestCommitRow, numberPrefix: String = "#")
    case note(String)
    case failure(String)
    case loading

    var label: String {
      switch self {
      case .base: "PR base (all changes)"
      case .commit(let commit, let prefix):
        [commit.headOfLabel(numberPrefix: prefix), commit.shortSha, commit.historyTitle]
          .compactMap { $0 }.joined(separator: ", ")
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
      case .commit(let commit, _): select(commit.sha)
      default: break
      }
    }

    func isCurrent(_ selected: String?) -> Bool {
      switch self {
      case .base: selected == nil
      case .commit(let commit, _): commit.sha == selected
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

  subscript(index: Int) -> Row {
    index < prefix.count
      ? prefix[index]
      : .commit(state.commits[index - prefix.count], numberPrefix: state.numberPrefix)
  }

  var allRows: [Row] {
    prefix + state.commits.map { .commit($0, numberPrefix: state.numberPrefix) }
  }

  func size(for proposal: ControlSizeLimit, style: Style) -> CGSize {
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

    init(_ environment: NativeViewContext) {
      (font, caption) = (environment.font(.callout), environment.font(.caption1))
      text = ThemeColor.primary.resolve(in: environment)
      secondary = ThemeColor.secondary.resolve(in: environment)
      failure = Theme.failure.resolve(in: environment)
      tint = ThemeColor.controlTint.resolve(in: environment)
    }

    var rowHeight: CGFloat {
      let height = font.lineHeight + Theme.Spacing.extraSmall * 2
      return platformValue(mac: height, ios: max(44, height))
    }

    func height(of row: Row, width: CGFloat) -> CGFloat {
      switch row {
      case .failure, .note:
        title(for: row).prHeight(for: width - Theme.Spacing.small * 2) + Theme.Spacing.extraSmall
          * 2
      default: rowHeight
      }
    }

    func title(for row: Row) -> NSAttributedString {
      switch row {
      case .commit(let commit, let prefix):
        let result = NSMutableAttributedString(string: "")
        if let headOf = commit.headOfLabel(numberPrefix: prefix) {
          result.append(
            NSAttributedString(
              string: " \(headOf) ",
              attributes: [
                .font: caption, .foregroundColor: PlatformColor.white, .backgroundColor: tint,
              ]))
          result.append(prText("  ", font: caption, color: secondary))
        }
        result.append(
          prText(
            commit.shortSha + "  ", font: .monospaced(size: caption.pointSize), color: secondary))
        result.append(prText(commit.historyTitle, font: font, color: text))
        return result
      case .base: return prText(row.label, font: font, color: text)
      case .failure: return prText(row.label, font: caption, color: failure)
      case .loading, .note: return prText(row.label, font: caption, color: secondary)
      }
    }
  }
}

final class PullRequestSinceListView: NativeLayoutView {
  let list = NativeListView<Int, PullRequestSinceOptions.Row>(
    style: .plain, rowHeight: .automatic(estimated: 30))
  private var options: PullRequestSinceOptions?
  private var style: PullRequestSinceOptions.Style?
  private var select: ((String?) -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(list)
    prConfigureList(list, label: "Changes since", reuseID: "since-option")
    list.canSelect = { $0.isChoice }
    list.typeSelectString = { $0.label }
    list.onActivate = { [weak self] row, _ in
      if let select = self?.select { row.choose(select) }
    }
    list.rowHeight = .measured(estimated: 30) { [weak self] row, width in
      self?.style?.height(of: row, width: width) ?? 30
    }
    list.makeRow = { _ in PullRequestSinceRowView() }
    list.configureRow = { [weak self] view, row, _ in
      guard let self, let style = self.style, let cell = view as? PullRequestSinceRowView else {
        return
      }
      cell.show(row, selected: self.options?.state.selected, style: style)
      cell.choose = { [weak self] in if let select = self?.select { row.choose(select) } }
    }
  }

  func update(
    _ state: PullRequestChangesSinceState, environment: NativeViewContext,
    select: @escaping (String?) -> Void
  ) {
    self.select = select
    let nextStyle = PullRequestSinceOptions.Style(environment)
    guard options?.state != state || style != nextStyle else { return }
    let next = PullRequestSinceOptions(state)
    (options, style) = (next, nextStyle)
    list.apply(rows: next.allRows, forceReload: true)
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    guard let options, let style else { return .zero }
    return options.size(for: limit, style: style)
  }
}

typealias MacPullRequestSinceCell = PullRequestSinceRowView

final class PullRequestSinceRowView: PullRequestPressableRow {
  private let title = NativeLabel(lines: 1)
  private let indicator = NativeIcon(symbol: "checkmark", pointSize: 12)
  private let spinner = NativeSpinner(size: .small, spinning: false)
  private let leading = NativeSlot()
  private let rowStack = prRow(
    insets: .init(horizontal: Theme.Spacing.small, vertical: Theme.Spacing.extraSmall))
  private var row: PullRequestSinceOptions.Row = .base
  var choose: (() -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    for child in [title, indicator, spinner] as [NativeView] {
      child.configureAccessibility(isElement: false)
    }
    rowStack.append(leading, fixed: 14)
    rowStack.append(title, share: 1)
    addSubview(rowStack)
    configureAccessibility(isElement: true)
  }

  func show(
    _ row: PullRequestSinceOptions.Row, selected: String?, style: PullRequestSinceOptions.Style
  ) {
    self.row = row
    let current = row.isCurrent(selected)
    title.maximumNumberOfLines = row.isChoice ? 1 : 0
    title.attributedText = style.title(for: row)
    indicator.show(symbol: "checkmark", pointSize: 12, tintColor: style.text)
    spinner.isSpinning = row == .loading
    leading.isHidden = !row.isChoice && row != .loading
    leading.content = row == .loading ? spinner : (current ? indicator : nil)
    configureAccessibility(
      label: row.label, role: row.isChoice ? .button : .staticText, selected: current)
    rowStack.invalidateMeasurement()
  }

  override func performAccessibilityPress() -> Bool {
    guard row.isChoice, let choose else { return false }
    choose()
    return true
  }
}
