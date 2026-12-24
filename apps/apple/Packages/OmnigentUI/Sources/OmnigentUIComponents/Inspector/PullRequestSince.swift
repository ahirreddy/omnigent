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
      #if os(iOS)
        let traits = UITraitCollection(
          preferredContentSizeCategory: environment.dynamicTypeSize.category)
        font = .preferredFont(forTextStyle: .callout, compatibleWith: traits)
        caption = .preferredFont(forTextStyle: .caption1, compatibleWith: traits)
      #else
        font = .preferredFont(forTextStyle: .callout)
        caption = .preferredFont(forTextStyle: .caption1)
      #endif
      text = ThemeColor.primary.resolve(in: environment)
      secondary = ThemeColor.secondary.resolve(in: environment)
      failure = Theme.failure.resolve(in: environment)
      tint = ThemeColor.controlTint.resolve(in: environment)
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
    #if os(macOS)
      list.tableView.setAccessibilityLabel("Changes since")
      list.selectionMode = .single(allowsEmpty: true)
      list.reuseID = { _ in "since-option" }
      list.makeRow = { _ in MacPullRequestSinceCell() }
      list.configureRow = { [weak self] view, row, _ in
        guard let self, let style = self.style, let cell = view as? MacPullRequestSinceCell else {
          return
        }
        cell.show(row, selected: self.options?.state.selected, style: style)
        cell.choose = { [weak self] in
          guard let select = self?.select else { return }
          row.choose(select)
        }
      }
    #else
      list.tableView.accessibilityLabel = "Changes since"
      list.selectionMode = .none
      list.reuseID = { _ in "option" }
      list.makeUIKitCell = { _, key in UITableViewCell(style: .default, reuseIdentifier: key) }
      list.configureUIKitCell = { [weak self] cell, row, _ in
        guard let self, let style = self.style else { return }
        let current = row.isCurrent(self.options?.state.selected)
        var content = UIListContentConfiguration.cell()
        content.attributedText = style.title(for: row)
        content.textProperties.numberOfLines = row.isChoice ? 1 : 0
        content.directionalLayoutMargins = .init(
          top: 0, leading: Theme.Spacing.small, bottom: 0, trailing: Theme.Spacing.small)
        cell.contentConfiguration = content
        cell.backgroundColor = .clear
        cell.selectionStyle = row.isChoice ? .default : .none
        cell.accessoryType = current ? .checkmark : .none
        if row == .loading {
          let spinner = UIActivityIndicatorView(style: .medium)
          spinner.startAnimating()
          cell.accessoryView = spinner
        } else {
          cell.accessoryView = nil
        }
        cell.accessibilityLabel = row.label
        cell.accessibilityTraits = row.isChoice ? .button : .staticText
        if current { cell.accessibilityTraits.insert(.selected) }
      }
    #endif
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
  final class MacPullRequestSinceCell: NSTableCellView {
    private let title = NSTextField(labelWithString: "")
    private let indicator = NSImageView()
    private var spinner: NSProgressIndicator?
    private var row: PullRequestSinceOptions.Row = .base
    var choose: (() -> Void)?

    override init(frame: NSRect) {
      super.init(frame: frame)
      title.lineBreakMode = .byTruncatingTail
      title.setAccessibilityElement(false)
      indicator.setAccessibilityElement(false)
      indicator.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)
      addSubview(title)
      addSubview(indicator)
      setAccessibilityElement(true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(
      _ row: PullRequestSinceOptions.Row, selected: String?, style: PullRequestSinceOptions.Style
    ) {
      self.row = row
      let current = row.isCurrent(selected)
      title.maximumNumberOfLines = row.isChoice ? 1 : 0
      title.lineBreakMode = row.isChoice ? .byTruncatingTail : .byWordWrapping
      title.attributedStringValue = style.title(for: row)
      indicator.isHidden = !current
      indicator.contentTintColor = style.text
      if row == .loading {
        if spinner == nil {
          let progress = NSProgressIndicator()
          progress.style = .spinning
          progress.controlSize = .small
          progress.isDisplayedWhenStopped = false
          addSubview(progress)
          spinner = progress
        }
        spinner?.startAnimation(nil)
      } else {
        spinner?.stopAnimation(nil)
      }
      setAccessibilityRole(row.isChoice ? .button : .staticText)
      setAccessibilityLabel(row.label)
      setAccessibilitySelected(current)
      needsLayout = true
    }

    override func layout() {
      super.layout()
      let edge = Theme.Spacing.small
      let iconWidth: CGFloat = 14
      let gap = row.isChoice || row == .loading ? iconWidth + edge : 0
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      let iconX = rtl ? bounds.width - edge - iconWidth : edge
      indicator.frame = CGRect(
        x: iconX, y: floor(bounds.midY - iconWidth / 2), width: iconWidth, height: iconWidth)
      spinner?.frame = indicator.frame
      let width = max(0, bounds.width - 2 * edge - gap)
      let height =
        title.cell?.cellSize(forBounds: CGRect(x: 0, y: 0, width: width, height: bounds.height))
        .height ?? title.intrinsicContentSize.height
      title.frame = CGRect(
        x: edge + (rtl ? 0 : gap), y: floor((bounds.height - height) / 2), width: width,
        height: height)
    }

    override func accessibilityPerformPress() -> Bool {
      guard row.isChoice, let choose else { return false }
      choose()
      return true
    }
  }
#endif
