import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The popover keeps its base and server messages in reading order above the commits.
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
      font = environment.font(.callout)
      caption = environment.font(.caption1)
      text = ThemeColor.primary.resolve(in: environment)
      secondary = ThemeColor.secondary.resolve(in: environment)
      failure = Theme.failure.resolve(in: environment)
      tint = ThemeColor.controlTint.resolve(in: environment)
    }

    var rowHeight: CGFloat {
      let height = font.lineHeight + Theme.Spacing.extraSmall * 2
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
      case .commit(let commit, let prefix):
        let result = NSMutableAttributedString(string: "")
        if let headOf = commit.headOfLabel(numberPrefix: prefix) {
          result.append(
            NSAttributedString(
              string: " \(headOf) ",
              attributes: [
                .font: caption, .foregroundColor: PlatformColor.white, .backgroundColor: tint,
              ]))
          result.append(string("  ", font: caption, color: secondary))
        }
        let mono = NativeFont.monospaced(size: caption.pointSize, weight: .regular)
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

// MARK: - MacPullRequestSinceList

/// Cross-platform "Changes since" commit chooser backed by ``NativeListView``.
struct PullRequestSinceList: NativeControlConfiguration {
  let state: PullRequestChangesSinceState
  let select: (String?) -> Void

  typealias Coordinator = Void
  typealias Control = PullRequestSinceListView

  func makeControl(context: Context) -> PullRequestSinceListView { PullRequestSinceListView() }

  func refresh(_ view: PullRequestSinceListView, context: Context) {
    view.update(state, style: .init(context.environment), select: select)
  }

  func measure(
    _ proposal: ControlSizeLimit, control view: PullRequestSinceListView, context: Context
  ) -> CGSize? {
    PullRequestSinceOptions(state).size(for: proposal, style: .init(context.environment))
  }
}

final class PullRequestSinceListView: NativeLayoutView {
  let list: NativeListView<Int, PullRequestSinceOptions.Row>
  private var options: PullRequestSinceOptions?
  private var style: PullRequestSinceOptions.Style?
  private var select: ((String?) -> Void)?

  override init(frame: CGRect) {
    list = NativeListView(style: .plain, rowHeight: .automatic(estimated: 30))
    super.init(frame: frame)
    addSubview(list)
    configureList()
  }

  private func configureList() {
    list.showsSeparators = false
    list.activationPolicy = .singleClick
    list.activatesOnReturn = true
    list.activatesOnSpace = true
    list.canSelect = { $0.isChoice }
    list.typeSelectString = { $0.label }
    list.onActivate = { [weak self] row, _ in
      guard let select = self?.select else { return }
      row.choose(select)
    }
    list.rowHeight = .measured(estimated: 30) { [weak self] row, width in
      guard let style = self?.style else { return 30 }
      return style.height(of: row, width: width)
    }
    list.tableView.configureAccessibility(label: "Changes since")
    #if os(macOS)
      list.selectionMode = .single(allowsEmpty: true)
    #else
      list.selectionMode = .none
    #endif
    list.reuseID = { _ in "since-option" }
    list.makeRow = { _ in PullRequestSinceRowView(frame: .zero) }
    list.configureRow = { [weak self] view, row, _ in
      guard let self, let style = self.style, let cell = view as? PullRequestSinceRowView else {
        return
      }
      cell.show(row, selected: self.options?.state.selected, style: style)
      cell.choose = { [weak self] in
        guard let select = self?.select else { return }
        row.choose(select)
      }
    }
  }

  func update(
    _ state: PullRequestChangesSinceState, style: PullRequestSinceOptions.Style,
    select: @escaping (String?) -> Void
  ) {
    self.select = select
    guard options?.state != state || self.style != style else { return }
    let next = PullRequestSinceOptions(state)
    options = next
    self.style = style
    list.apply(rows: next.allRows, forceReload: true)
  }
}

#if os(macOS)
  typealias MacPullRequestSinceCell = PullRequestSinceRowView
#endif

final class PullRequestSinceRowView: NativeLayoutView {
  private let title = NativeLabel(lines: 1)
  private let indicator = NativeIcon(symbol: "checkmark", pointSize: 12)
  private let spinner = NativeSpinner(size: .small, spinning: false)
  private var row: PullRequestSinceOptions.Row = .base
  var choose: (() -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    for child in [title, indicator, spinner] as [NativeView] {
      child.configureAccessibility(isElement: false)
      addSubview(child)
    }
    configureAccessibility(isElement: true)
  }

  func show(
    _ row: PullRequestSinceOptions.Row, selected: String?, style: PullRequestSinceOptions.Style
  ) {
    self.row = row
    let current = row.isCurrent(selected)
    title.maximumNumberOfLines = row.isChoice ? 1 : 0
    title.attributedText = style.title(for: row)
    indicator.isHidden = !current
    indicator.show(symbol: "checkmark", pointSize: 12, tintColor: style.text)
    spinner.isHidden = row != .loading
    spinner.isSpinning = row == .loading
    configureAccessibility(
      label: row.label, role: row.isChoice ? .button : .staticText, selected: current)
    requestLayout()
  }

  override func arrange(in rect: CGRect) {
    let edge = Theme.Spacing.small
    let iconSide: CGFloat = 14
    let gap = row.isChoice || row == .loading ? iconSide + edge : 0
    let rtl = isLayoutRightToLeft
    let iconX = rtl ? rect.width - edge - iconSide : edge
    let iconRect = CGRect(
      x: iconX, y: floor(rect.midY - iconSide / 2), width: iconSide, height: iconSide)
    indicator.place(in: iconRect)
    spinner.place(in: iconRect)
    let width = max(0, rect.width - 2 * edge - gap)
    let height = min(rect.height, title.height(for: width))
    title.place(
      x: edge + (rtl ? 0 : gap), y: floor((rect.height - height) / 2), width: width, height: height)
  }

  #if os(macOS)
    override func accessibilityPerformPress() -> Bool {
      guard row.isChoice, let choose else { return false }
      choose()
      return true
    }
  #else
    override func accessibilityActivate() -> Bool {
      guard row.isChoice, let choose else { return false }
      choose()
      return true
    }
  #endif
}
