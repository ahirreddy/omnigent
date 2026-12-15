import OmnigentPlatform
import PDFKit

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A PDF, as the web's `PdfViewer` shows it: its pages in a column fit to the width, a toolbar
/// with the page count and zoom, and a note when the server cut the file or it does not open.
struct PDFPreviewView: WorkspaceScreen {
  let data: Data
  let truncated: Bool
  /// The file, for comments on its text.
  var path = ""
  /// Comments on its selected text; `nil` offers none.
  var review: FileReviewContext?
  /// The comment the panel shows; a highlight's click selects its comment.
  var selectedCommentID: NativeValue<String?> = .constant(nil)
  /// Opens the comment composer on the selected text.
  var comment: ((FileTextSpan) -> Void)?

  func makeView() -> NativeView {
    let view = PDFPane(frame: .zero)
    update(view)
    return view
  }

  func update(_ view: NativeView, context: NativeViewContext?) {
    guard let pane = view as? PDFPane else { return }
    pane.bind(context) { [weak pane] in pane?.show(self) }
  }

  /// Zoom bounds and step, as on the web.
  static let minimumScale = 0.5
  static let maximumScale = 3.0
  static let scaleStep = 0.25

  /// The open comments' highlights; the panel's comment stands out.
  fileprivate var marks: [PDFCommentMark] {
    (review?.openComments ?? []).compactMap { comment in
      comment.pdfMark.map {
        PDFCommentMark(
          commentID: comment.id, mark: $0,
          isSelected: comment.id == selectedCommentID.value)
      }
    }
  }

  /// "1 page", "12 pages"; nothing before the count is known.
  static func pageCount(_ pages: Int) -> String {
    pages > 0 ? "\(pages) page\(pages == 1 ? "" : "s")" : ""
  }

  /// "125%".
  static func percent(_ scale: Double) -> String { "\(Int((scale * 100).rounded()))%" }

  /// One step smaller, not below the minimum.
  static func zoomedOut(_ scale: Double) -> Double { max(minimumScale, scale - scaleStep) }

  /// One step larger, not above the maximum.
  static func zoomedIn(_ scale: Double) -> Double { min(maximumScale, scale + scaleStep) }

  /// What a PDF the server cut shows, as on the web.
  static let truncatedMessage = "PDF is too large to preview (truncated by the server)."
  /// What a PDF that does not open shows.
  static let unreadableMessage = "Unable to render PDF."
  /// The web's `TruncatedBanner`.
  static let truncatedBanner =
    "This file is too large to load fully \u{2014} showing a truncated preview. Editing is "
    + "disabled to avoid overwriting the rest of the file; download it to view or edit the "
    + "full content."
}

/// PDFKit's view: continuous pages, fit to the width at 100%, with the comments' highlights.
private final class PDFPane: WorkspaceSurface {
  private let coordinator = PDFCommentCoordinator()
  private let view = PDFView()
  private let banner = WorkspaceNotice(frame: .zero)
  private let note = WorkspaceLabel(secondary: true)
  private let toolbar = WorkspaceControlRow(frame: .zero)
  private let count = WorkspaceLabel(style: .caption, secondary: true, lines: 1)
  private let comment = WorkspaceButton(
    "Comment", symbol: "text.bubble",
    id: "workspace.pdf.comment", iconOnly: true)
  private let zoom = PreviewZoomButtons()
  private var preview: PDFPreviewView?
  private var selection: FileTextSpan?
  private var scale = 1.0
  private var size: CGSize?

  override init(frame: CGRect) {
    super.init(frame: frame)
    note.identify("workspace.pdf.note")
    note.align(.center)
    count.identify("workspace.pdf.pages")
    view.identify("workspace.pdf")
    view.displayMode = .singlePageContinuous
    view.displayDirection = .vertical
    view.displaysPageBreaks = true
    coordinator.observe(view)
    coordinator.selected = { [weak self] span in
      self?.selection = span
      self?.updateComment()
    }
    coordinator.opened = { [weak self] id in self?.preview?.selectedCommentID.value = id }
    comment.invoke = { [weak self] in
      guard let self, let selection else { return }
      preview?.comment?(selection)
    }
    zoom.reset.invoke = { [weak self] in self?.setScale(1) }
    zoom.increase.invoke = { [weak self] in
      guard let self else { return }
      setScale(PDFPreviewView.zoomedIn(scale))
    }
    zoom.decrease.invoke = { [weak self] in
      guard let self else { return }
      setScale(PDFPreviewView.zoomedOut(scale))
    }
    toolbar.trailing = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(_ next: PDFPreviewView) {
    if preview?.data != next.data || preview?.truncated != next.truncated {
      if let old = view.document { coordinator.draw([], on: old) }
      selection = nil
      size = nil
      scale = 1
      view.document = next.truncated ? nil : PDFDocument(data: next.data)
    }
    preview = next
    let ready = view.document != nil
    display(view, when: ready)
    display(banner, when: next.truncated)
    display(note, when: !ready)
    display(count, when: ready)
    display(toolbar, when: ready)
    guard let document = view.document else {
      if next.truncated { banner.show(PDFPreviewView.truncatedBanner) }
      note.value =
        next.truncated ? PDFPreviewView.truncatedMessage : PDFPreviewView.unreadableMessage
      return
    }
    count.value = PDFPreviewView.pageCount(document.pageCount)
    coordinator.path = next.path
    coordinator.draw(next.marks, on: document)
    var controls = zoom.buttons
    if next.review?.canComment == true && next.comment != nil { controls.insert(comment, at: 0) }
    updateComment()
    updateZoom()
    toolbar.use(context)
    toolbar.show(controls)
  }

  private func updateComment() {
    comment.isEnabled = context.isEnabled && selection != nil
    let help = selection == nil ? "Select text to comment on it" : "Add a comment"
    #if os(macOS)
      comment.toolTip = help
    #else
      comment.accessibilityHint = help
    #endif
  }

  private func setScale(_ next: Double) {
    scale = next
    size = nil
    updateZoom()
    requestLayout()
  }

  private func updateZoom() {
    zoom.show(
      scale, minimum: PDFPreviewView.minimumScale, maximum: PDFPreviewView.maximumScale,
      enabled: context.isEnabled)
  }

  override func placeContents() {
    let width = bounds.width
    guard view.document != nil else {
      let height = preview?.truncated == true ? banner.height(for: width) : 0
      banner.place(x: 0, y: 0, width: width, height: height)
      let noteHeight = note.height(for: max(1, width - 48))
      note.place(
        x: 24, y: max(height, (bounds.height + height - noteHeight) / 2),
        width: width - 48, height: noteHeight)
      return
    }
    let available = max(1, width - 24)
    let compact = toolbar.preferredWidth + count.intrinsicContentSize.width + 8 > available
    let toolbarWidth = min(toolbar.preferredWidth, available)
    let controlsHeight = toolbar.height(for: toolbarWidth)
    let titleHeight = count.intrinsicContentSize.height
    let total = compact ? controlsHeight + titleHeight + 4 : max(controlsHeight, titleHeight)
    position(
      count, leading: 12, top: compact ? 6 : 6 + floor((total - titleHeight) / 2),
      width: compact ? available : available - 8 - toolbarWidth, height: titleHeight)
    position(
      toolbar, leading: width - 12 - toolbarWidth, top: 6 + total - controlsHeight,
      width: toolbarWidth, height: controlsHeight)
    view.place(x: 0, y: total + 12, width: width, height: bounds.height - total - 12)
    if size != view.bounds.size && view.bounds.width > 0 && view.bounds.height > 0 {
      size = view.bounds.size
      view.autoScales = scale == 1
      if scale != 1 { view.scaleFactor = view.scaleFactorForSizeToFit * scale }
    }
  }
}

final class PreviewZoomButtons {
  let reset = WorkspaceButton("100%")
  let decrease = WorkspaceButton("Zoom Out", symbol: "minus.magnifyingglass", iconOnly: true)
  let increase = WorkspaceButton("Zoom In", symbol: "plus.magnifyingglass", iconOnly: true)
  var buttons: [NativeView] { [reset, decrease, increase] }

  func show(_ scale: Double, minimum: Double, maximum: Double, enabled: Bool) {
    reset.rename(PDFPreviewView.percent(scale))
    reset.identify(nil, label: "Reset zoom")
    #if os(macOS)
      reset.toolTip = "Reset zoom"
    #endif
    reset.isEnabled = enabled && scale != 1
    decrease.isEnabled = enabled && scale > minimum
    increase.isEnabled = enabled && scale < maximum
  }
}
