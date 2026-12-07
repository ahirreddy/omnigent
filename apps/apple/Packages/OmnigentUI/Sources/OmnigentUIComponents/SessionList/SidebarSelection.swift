import SwiftUI

#if os(macOS)
  import AppKit
#endif

extension View {
  /// Marks a selectable sidebar row. The system draws list selection in the saturated accent
  /// (or a flat gray), so the selected row gets the softened theme selection behind it instead
  /// (the web's `--sidebar-active`); on macOS the table's own highlight is also turned off.
  /// Selection itself stays the list's: arrow keys, type-select, VoiceOver's "selected", swipe
  /// actions and the Delete command work as before.
  /// - Parameters:
  ///   - isSelected: Whether this row is the list's selection.
  ///   - indent: How far the row sits in, nested in its family; its fill starts there.
  ///   - box: Its part of its project's box, drawn behind it; `nil` outside a project.
  /// - Returns: The row.
  func sidebarSelection(
    _ isSelected: Bool, indent: CGFloat = 0, box: SidebarBoxPart? = nil
  ) -> some View {
    modifier(SidebarSelectionModifier(isSelected: isSelected, indent: indent, box: box))
  }

  /// A sidebar row's icon in the text color. The iOS sidebar style tints icons with the system
  /// accent, inside the label, so the tint itself is set; the Mac source list already draws them
  /// neutral (and dims them with the window).
  /// - Returns: The row.
  func neutralSidebarIcon() -> some View {
    #if os(iOS)
      foregroundStyle(ThemeColor.primary).tint(ThemeColor.primary)
    #else
      self
    #endif
  }
}

private struct SidebarSelectionModifier: ViewModifier {
  let isSelected: Bool
  let indent: CGFloat
  let box: SidebarBoxPart?
  @State private var isHovered = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  #if os(macOS)
    @Environment(\.isAppKitSidebarList) private var isAppKitSidebarList
    @Environment(\.appKitSessionHovered) private var tableSessionHover
  #endif

  @ViewBuilder func body(content: Content) -> some View {
    #if os(macOS)
      if isAppKitSidebarList {
        content.padding(.horizontal, SidebarBoxMetrics.padding)
          .frame(maxWidth: .infinity, alignment: .leading)
          // The table host already insets content; paint from the same bounds as its native cells.
          .background { fill.padding(.horizontal, -Theme.Spacing.medium) }
          .onHover { isHovered = $0 }
      } else {
        content
          .background { SidebarTableStyle().accessibilityHidden(true) }
          .onHover { isHovered = $0 }
          .listRowBackground(fill)
      }
    #else
      content.foregroundStyle(.primary)
        .environment(\.backgroundProminence, .standard)
        .listRowBackground(fill)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    #endif
  }

  private var showHover: Bool {
    #if os(macOS)
      isHovered || (isAppKitSidebarList && tableSessionHover)
    #else
      isHovered
    #endif
  }

  private var fill: some View {
    ZStack {
      if let box { SidebarProjectBox(part: box) }
      SidebarSelectionBackground(isSelected: isSelected, isHovered: showHover, box: box)
        .padding(.leading, indent)
    }
    .animation(reduceMotion ? nil : Theme.Motion.feedback, value: showHover)
  }
}

/// The selected row's fill: the softened theme selection while the window is active, a neutral
/// fill while it is not (as the system's own unemphasized selection). Hover uses the same shape
/// and layers over the selection, so a hovered selected row reads as both.
struct SidebarSelectionBackground: View {
  let isSelected: Bool
  var isHovered = false
  /// Its row's part of a project's box: the fill keeps the box's padding inside it.
  var box: SidebarBoxPart?
  #if os(macOS)
    @Environment(\.appearsActive) private var appearsActive
    private static let cornerRadius = Theme.Radius.small
    private static let inset = Theme.Spacing.medium
  #else
    // The system's own sidebar selection shape: the full row, rounder.
    private let appearsActive = true
    @Environment(\.hingePosture) private var posture
    @Environment(\.colorScheme) private var scheme
    private static let cornerRadius = Theme.Radius.large
    private static let inset: CGFloat = 0
  #endif
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    if isSelected || isHovered {
      let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
      shape
        .fill(isSelected ? AnyShapeStyle(fill) : AnyShapeStyle(.clear))
        .overlay { shape.fill(ThemeColor.hover.opacity(isHovered ? 1 : 0)) }
        .overlay {
          if isSelected, contrast == .increased {
            shape.strokeBorder(ThemeColor.border)
          }
        }
        .padding(.horizontal, inset)
        .padding(.top, edge(box?.opens == true))
        .padding(.bottom, edge(box?.closes == true))
    }
  }

  /// Inside a box, the corners follow the box's and the fill keeps its padding from each edge.
  private var cornerRadius: CGFloat {
    box == nil ? Self.cornerRadius : SidebarBoxMetrics.radius - SidebarBoxMetrics.padding
  }

  private var inset: CGFloat {
    #if os(iOS)
      if posture != .unavailable, box == nil { return 8 }
    #endif
    return box == nil ? Self.inset : SidebarBoxMetrics.inset + SidebarBoxMetrics.padding
  }

  /// Above or below the fill: past the box's own gap where the box ends there.
  private func edge(_ boxEnds: Bool) -> CGFloat {
    boxEnds ? SidebarBoxMetrics.gap + SidebarBoxMetrics.padding : 1
  }

  private var fill: ThemeColor {
    #if os(iOS)
      if posture != .unavailable {
        return ThemeColor.primary.opacity(scheme == .light ? 0.05 : 0.16)
      }
    #endif
    return appearsActive ? Theme.selection : ThemeColor.primary.opacity(0.08)
  }
}

#if os(macOS)

  /// Turns off the enclosing table's own selection highlight and its indent of a folder's rows.
  /// It sits in a row, so the table is one of its ancestors; the style is set again whenever
  /// the row moves, since SwiftUI may rebuild the table.
  private struct SidebarTableStyle: NSViewRepresentable {
    func makeNSView(context: Context) -> TableStyleView { TableStyleView() }

    func updateNSView(_ view: TableStyleView, context: Context) {
      view.styleTable()
    }

    final class TableStyleView: NSView {
      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        styleTable()
      }

      override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        styleTable()
      }

      override func hitTest(_ point: NSPoint) -> NSView? { nil }

      func styleTable() {
        // `superview` is `unowned(unsafe)` in AppKit. Each step reads it on the main thread
        // while this view is in the hierarchy, so every ancestor is alive.
        var ancestor = unsafe superview
        var rowView: NSTableRowView?
        while let view = ancestor, !(view is NSTableView) {
          if rowView == nil, let row = view as? NSTableRowView { rowView = row }
          ancestor = unsafe view.superview
        }
        guard let table = ancestor as? NSTableView else { return }
        if unsafe window != nil { SidebarRowShownSignpost.rowsShown(table.numberOfRows) }
        if table.selectionHighlightStyle != .none { table.selectionHighlightStyle = .none }
        guard let outline = table as? NSOutlineView else { return }
        // The rows draw their own indent (`SessionFamilyMetrics`). Taking SwiftUI's away leaves
        // the rows laid out with it misplaced, so all are checked then; otherwise a row checks
        // only itself, since every row asks as it updates and a check of all walks every row.
        if outline.indentationPerLevel != 0 {
          outline.indentationPerLevel = 0
          Self.placeMisplacedRows(of: outline)
        } else if let rowView, Self.isMisplaced(rowView, in: outline) {
          Self.placeRowsAgain(of: outline)
        }
      }

      /// A row laid out while the list still had SwiftUI's indent keeps it, 9 points in: a new
      /// window's first rows, now and then. A column width change places every row's cells again.
      private static func placeMisplacedRows(of outline: NSOutlineView) {
        var misplaced = false
        outline.enumerateAvailableRowViews { rowView, _ in
          if isMisplaced(rowView, in: outline) { misplaced = true }
        }
        if misplaced { placeRowsAgain(of: outline) }
      }

      private static func isMisplaced(_ rowView: NSTableRowView, in outline: NSOutlineView) -> Bool
      {
        let row = outline.row(for: rowView)
        guard row >= 0, let cell = rowView.view(atColumn: 0) as? NSView else { return false }
        let place = rowView.convert(outline.frameOfCell(atColumn: 0, row: row), from: outline)
        return abs(cell.frame.minX - place.minX) > 0.5
      }

      private static func placeRowsAgain(of outline: NSOutlineView) {
        guard let column = outline.tableColumns.first else { return }
        column.width -= 1
        column.width += 1
      }
    }
  }
#endif

/// The session whose title is edited in place, and the text.
struct SidebarInlineEdit {
  var session: SessionSummary?
  var text = ""

  mutating func begin(_ session: SessionSummary) {
    text = session.title
    self.session = session
  }

  /// The field's hooks for the edit in `edit`.
  static func field(
    _ edit: Binding<Self>, rename: ((SessionSummary, String) -> Void)?
  ) -> InlineRename {
    let id = edit.wrappedValue.session?.id
    let text = Binding(
      get: { edit.wrappedValue.text },
      set: { value in
        if id == edit.wrappedValue.session?.id { edit.wrappedValue.text = value }
      })
    return InlineRename(
      text: text,
      commit: {
        guard id == edit.wrappedValue.session?.id,
          let (session, title) = edit.wrappedValue.finish()
        else { return }
        rename?(session, title)
      },
      cancel: {
        if id == edit.wrappedValue.session?.id { edit.wrappedValue.session = nil }
      })
  }

  /// Ends the edit. Returns the session and its new title, trimmed; `nil` when there's nothing to
  /// save (no edit, or a title that is empty, unchanged or too long).
  mutating func finish() -> (session: SessionSummary, title: String)? {
    guard let session else { return nil }
    self.session = nil
    let title = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty, title != session.title, title.count <= SessionDialogs.maxTitleLength
    else { return nil }
    return (session, title)
  }
}
