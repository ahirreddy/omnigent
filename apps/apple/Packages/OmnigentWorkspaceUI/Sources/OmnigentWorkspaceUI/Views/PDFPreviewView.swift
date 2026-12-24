import ModelIO
import OmnigentCoreFFI
import OmnigentPlatform
import PDFKit
import SceneKit
import SceneKit.ModelIO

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

// MARK: - Comment Marks

/// A saved comment's place on a PDF, as a highlight over the text it is on.
struct PDFCommentMark: Hashable {
  let commentID: String
  let mark: PdfMark
  let isSelected: Bool
}

/// The PDF's text selection and comment highlights, kept on a `PDFView` (the web's PDF text
/// layer and comment layer): a selection becomes a span to comment on, and a highlight's click
/// selects its comment. Highlights are drawn over the pages, never written into the file.
@MainActor
final class PDFCommentCoordinator {
  /// Told the selected text as a span, or `nil` when nothing is selected.
  var selected: (FileTextSpan?) -> Void = { _ in }
  /// Told a clicked highlight's comment.
  var opened: (String) -> Void = { _ in }
  var path = ""
  private var drawn: [PDFCommentMark: [PDFAnnotation]] = [:]
  private var observers: [any NSObjectProtocol] = []

  isolated deinit {
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
  }

  /// Watches `view` for selections and highlight clicks.
  func observe(_ view: PDFView) {
    let center = NotificationCenter.default
    let selectionChanged: @Sendable (Notification) -> Void = { [weak self, weak view] _ in
      MainActor.assumeIsolated {
        guard let self, let view else { return }
        self.selected(Self.span(view.currentSelection, in: view.document, path: self.path))
      }
    }
    let annotationHit: @Sendable (Notification) -> Void = { [weak self] note in
      let id = (note.userInfo?["PDFAnnotationHit"] as? PDFAnnotation)?.userName
      MainActor.assumeIsolated {
        if let id, id.hasPrefix(Self.markPrefix) {
          self?.opened(String(id.dropFirst(Self.markPrefix.count)))
        }
      }
    }
    observers = [
      center.addObserver(
        forName: .PDFViewSelectionChanged, object: view, queue: .main, using: selectionChanged),
      center.addObserver(
        forName: .PDFViewAnnotationHit, object: view, queue: .main, using: annotationHit),
    ]
  }

  /// Draws `marks` over `document`, replacing the ones drawn before.
  func draw(_ marks: [PDFCommentMark], on document: PDFDocument) {
    let wanted = Set(marks)
    for (mark, annotations) in drawn where !wanted.contains(mark) {
      for annotation in annotations { annotation.page?.removeAnnotation(annotation) }
      drawn[mark] = nil
    }
    for mark in marks where drawn[mark] == nil {
      guard let page = document.page(at: mark.mark.page - 1) else { continue }
      let box = page.bounds(for: .cropBox)
      drawn[mark] = mark.mark.rects.map { rect in
        let annotation = PDFAnnotation(
          bounds: Self.pageRect(rect, in: box), forType: .highlight, withProperties: nil)
        annotation.color = Self.highlight(selected: mark.isSelected)
        annotation.userName = Self.markPrefix + mark.commentID
        page.addAnnotation(annotation)
        return annotation
      }
    }
  }

  private static let markPrefix = "omnigent.comment."

  #if os(macOS)
    private static func highlight(selected: Bool) -> NSColor {
      NSColor.systemYellow.withAlphaComponent(selected ? 0.6 : 0.3)
    }
  #else
    private static func highlight(selected: Bool) -> UIColor {
      UIColor.systemYellow.withAlphaComponent(selected ? 0.6 : 0.3)
    }
  #endif

  /// `rect`, as fractions from the page's top left, in the page's own coordinates.
  static func pageRect(_ rect: CGRect, in box: CGRect) -> CGRect {
    CGRect(
      x: box.minX + rect.minX * box.width, y: box.maxY - rect.maxY * box.height,
      width: rect.width * box.width, height: rect.height * box.height)
  }

  /// `bounds` on the page as fractions from its top left, as the web stores them.
  static func fraction(_ bounds: CGRect, in box: CGRect) -> CGRect? {
    guard box.width > 0, box.height > 0, bounds.width > 0, bounds.height > 0 else { return nil }
    return CGRect(
      x: (bounds.minX - box.minX) / box.width, y: (box.maxY - bounds.maxY) / box.height,
      width: bounds.width / box.width, height: bounds.height / box.height)
  }

  /// The selection's text and lines on its first page; `nil` for a blank selection.
  static func span(_ selection: PDFSelection?, in document: PDFDocument?, path: String)
    -> FileTextSpan?
  {
    guard let selection, let document, let page = selection.pages.first,
      let text = selection.string,
      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return nil }
    let box = page.bounds(for: .cropBox)
    let rects = selection.selectionsByLine().compactMap { line in
      line.pages.contains(page) ? fraction(line.bounds(for: page), in: box) : nil
    }
    guard !rects.isEmpty else { return nil }
    let mark = PdfMark(page: document.index(for: page) + 1, rects: rects)
    return .pdf(text, mark: mark, path: path)
  }
}

// MARK: - 3D Model Preview

/// A 3D model in an interactive view (the web's `ModelViewer`): drag to orbit, scroll or pinch
/// to zoom, lit and framed by the system. STL carries no material, so it gets a plain one.
struct ModelPreviewView: WorkspaceScreen {
  let format: ModelFormat
  let data: Data
  let truncated: Bool

  func makeView() -> NativeView {
    let view = ModelPane(frame: .zero)
    update(view)
    return view
  }

  func update(_ view: NativeView, context: NativeViewContext?) {
    guard let pane = view as? ModelPane else { return }
    pane.bind(context) { [weak pane] in pane?.show(self) }
  }

  /// What a model the server cut shows, as a PDF's does.
  static let truncatedMessage = "3D model is too large to preview (truncated by the server)."

  /// The file extension Model I/O reads the format by.
  static func fileExtension(_ format: ModelFormat) -> String {
    switch format {
    case .stl: "stl"
    case .threeMf: "3mf"
    case .obj: "obj"
    }
  }

  /// Whether this device's Model I/O reads the format.
  static func canRead(_ format: ModelFormat) -> Bool {
    MDLAsset.canImportFileExtension(fileExtension(format))
  }

  /// The model as a scene, read through a temporary file, as Model I/O reads by name.
  static func scene(_ data: Data, format: ModelFormat) -> SCNScene? {
    let url = FileManager.default.temporaryDirectory
      .appending(path: "omnigent-model-\(UUID().uuidString).\(fileExtension(format))")
    defer { try? FileManager.default.removeItem(at: url) }
    guard (try? data.write(to: url)) != nil else { return nil }
    let asset = MDLAsset(url: url)
    // Model I/O reads what it cannot parse as an empty asset.
    guard asset.count >= 1 else { return nil }
    asset.loadTextures()
    let scene = SCNScene(mdlAsset: asset)
    if format == .stl {
      for node in meshes(in: scene) { node.geometry?.materials = [plainMaterial()] }
    }
    return scene
  }

  /// The scene's nodes that draw geometry.
  static func meshes(in scene: SCNScene) -> [SCNNode] {
    var pending = [scene.rootNode]
    var meshes: [SCNNode] = []
    while let node = pending.popLast() {
      if node.geometry != nil { meshes.append(node) }
      pending += node.childNodes
    }
    return meshes
  }

  private static func plainMaterial() -> SCNMaterial {
    let material = SCNMaterial()
    material.lightingModel = .physicallyBased
    material.metalness.contents = 0.1
    material.roughness.contents = 0.6
    #if os(macOS)
      material.diffuse.contents = NSColor.systemGray
    #else
      material.diffuse.contents = UIColor.systemGray
    #endif
    return material
  }
}

/// SceneKit's view: system lighting, the camera framing the model, orbit and zoom by hand.
private final class ModelPane: WorkspaceSurface {
  private let note = WorkspaceLabel(secondary: true)
  private let progress = LoadingCaptionView(title: "Loading 3D model\u{2026}")
  private var sceneView: SCNView?
  private var pending: Task<Void, Never>?
  private var previous: ModelPreviewView?

  override init(frame: CGRect) {
    super.init(frame: frame)
    note.align(.center)
    note.identify("workspace.model.note")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  isolated deinit { pending?.cancel() }

  func show(_ model: ModelPreviewView) {
    guard
      previous?.data != model.data || previous?.format != model.format
        || previous?.truncated != model.truncated
    else { return }
    previous = model
    pending?.cancel()
    sceneView?.removeFromSuperview()
    sceneView = nil
    progress.removeFromSuperview()
    note.removeFromSuperview()
    if model.truncated {
      failure(ModelPreviewView.truncatedMessage)
    } else if !ModelPreviewView.canRead(model.format) {
      failure("This 3D format can\u{2019}t be previewed here. Download the file to open it.")
    } else {
      addSubview(progress)
      pending = Task { [weak self] in
        guard !Task.isCancelled, let self else { return }
        progress.removeFromSuperview()
        guard let scene = ModelPreviewView.scene(model.data, format: model.format) else {
          failure("Unable to render this 3D model.")
          return
        }
        let view = SCNView()
        view.scene = scene
        view.autoenablesDefaultLighting = true
        view.allowsCameraControl = true
        view.backgroundColor = .clear
        view.antialiasingMode = .multisampling4X
        view.identify("workspace.model", label: "3D model")
        sceneView = view
        addSubview(view)
        requestLayout()
      }
    }
  }

  private func failure(_ message: String) {
    note.value = message
    addSubview(note)
    requestLayout()
  }

  override func placeContents() {
    progress.place(in: bounds)
    sceneView?.place(in: bounds)
    let width = max(1, bounds.width - 48)
    let height = note.height(for: width)
    note.place(x: 24, y: (bounds.height - height) / 2, width: width, height: height)
  }
}
