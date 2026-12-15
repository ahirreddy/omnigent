import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct SpreadsheetView: WorkspaceScreen {
  let preview: SpreadsheetPreview
  let download: (() -> Void)?

  func makeView() -> NativeView {
    let pane = SpreadsheetPane(frame: .zero)
    update(pane)
    return pane
  }

  func update(_ view: NativeView, context: NativeViewContext?) {
    guard let pane = view as? SpreadsheetPane else { return }
    pane.bind(context) { [weak pane] in pane?.show(preview, download: download) }
  }
}

private final class SpreadsheetPane: WorkspaceSurface {
  private let segments = WorkspaceSegments(label: "Sheet", id: "workspace.spreadsheet.sheets")
  private let picker = WorkspaceMenuButton()
  private let status = WorkspaceStatus(frame: .zero)
  private var grid: DataTablePane?
  private var selection = 0
  private var sheets: [SpreadsheetSheet] = []
  private var download: (() -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    picker.identify("workspace.spreadsheet.sheets")
    status.identify("workspace.spreadsheet.message")
    segments.choose = { [weak self] in self?.select($0) }
    picker.commands = { [weak self] in
      guard let self else { return [] }
      return sheets.enumerated().map { index, sheet in
        WorkspaceCommand(title: sheet.name, selected: index == selection) { [weak self] in
          self?.select(index)
        }
      }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(_ preview: SpreadsheetPreview, download: (() -> Void)?) {
    self.download = download
    switch preview {
    case .unreadable(let message):
      sheets = []
      unavailable("Can\u{2019}t Preview File", message)
    case .sheets(let sheets):
      self.sheets = sheets
      if sheets.isEmpty {
        unavailable("No Sheets", "This workbook has no sheets.", symbol: "tablecells")
      } else {
        select(min(selection, sheets.count - 1))
      }
    }
  }

  private func select(_ index: Int) {
    guard sheets.indices.contains(index) else { return }
    if index != selection {
      grid?.removeFromSuperview()
      grid = nil
    }
    selection = index
    let sheet = sheets[index]
    if sheets.count > 1 {
      if sheets.count <= 6 { segments.show(sheets.map(\.name), selected: selection) }
      picker.show(sheet.name, symbol: "tablecells", help: "Sheet")
      picker.isEnabled = context.isEnabled
      segments.isEnabled = context.isEnabled
    }
    if let table = sheet.table {
      let pane = grid ?? DataTablePane(frame: .zero)
      grid = pane
      display(pane, when: true)
      status.removeFromSuperview()
      DataTableView(table: table).update(pane, context: context)
    } else if let message = sheet.message {
      unavailable("Can\u{2019}t Preview Sheet", message)
    } else {
      unavailable("Empty Sheet", "This sheet is empty.", symbol: "tablecells")
    }
    requestLayout()
  }

  private func unavailable(
    _ title: String, _ detail: String, symbol: String = "tablecells.badge.ellipsis"
  ) {
    grid?.removeFromSuperview()
    grid = nil
    display(status, when: true)
    status.use(context)
    status.show(
      title, symbol: symbol, detail: detail, button: "Download",
      buttonID: "workspace.spreadsheet.download", perform: download)
  }

  override func placeContents() {
    let available = max(0, bounds.width - 20)
    #if os(macOS)
      let compact = false
    #else
      let compact = traitCollection.horizontalSizeClass == .compact
    #endif
    let menu = compact || sheets.count > 6 || segments.intrinsicContentSize.width > available
    display(segments, when: sheets.count > 1 && !menu)
    display(picker, when: sheets.count > 1 && menu)
    var top: CGFloat = 0
    if sheets.count > 1 {
      let selector: NativeView = menu ? picker : segments
      let size = selector.intrinsicContentSize
      let height = max(24, size.height)
      position(selector, leading: 10, top: 6, width: min(available, size.width), height: height)
      top = height + 12
    }
    let content: NativeView = grid ?? status
    content.place(x: 0, y: top, width: bounds.width, height: bounds.height - top)
  }
}
