import CoreGraphics
import Foundation
import ModelIO
import OmnigentCoreFFI
import OmnigentPlatform
import PDFKit
import SceneKit
import SceneKit.ModelIO

struct PDFPreviewView: SurfaceScreen {
  static let minimumScale = 0.5, maximumScale = 3.0, scaleStep = 0.25
  static let truncatedBanner = "This file is too large to load fully \u{2014} showing a truncated preview. Editing is disabled to avoid overwriting the rest of the file; download it to view or edit the full content."
  let data: Data, truncated: Bool
  var path = "", review: FileReviewContext?, selectedCommentID: NativeValue<String?> = .constant(nil), comment: ((FileTextSpan) -> Void)?
  func render(in surface: PDFPane) { surface.show(self) }
  fileprivate var marks: [PDFCommentMark] {
    (review?.openComments ?? []).compactMap { comment in comment.pdfMark.map { PDFCommentMark(commentID: comment.id, mark: $0, isSelected: comment.id == selectedCommentID.value) } }
  }
}
final class PDFPane: WorkspaceSurface {
  private let coordinator = PDFCommentCoordinator(), view = PDFView(), banner = WorkspaceNotice(frame: .zero)
  private let note = WorkspaceLabel(secondary: true), toolbar = WorkspaceControlRow(frame: .zero)
  private let count = WorkspaceLabel(style: .caption, secondary: true, lines: 1), zoom = PreviewZoomButtons()
  private let comment = WorkspaceButton("Comment", symbol: "text.bubble", id: "workspace.pdf.comment", iconOnly: true)
  private var preview: PDFPreviewView?, selection: FileTextSpan?, scale = 1.0, size: CGSize?
  override init(frame: CGRect) {
    super.init(frame: frame)
    note.identify("workspace.pdf.note")
    note.align(.center)
    count.identify("workspace.pdf.pages")
    view.identify("workspace.pdf")
    (view.displayMode, view.displayDirection, view.displaysPageBreaks, toolbar.trailing) = (.singlePageContinuous, .vertical, true, true)
    coordinator.observe(view)
    coordinator.selected = { [weak self] in
      self?.selection = $0
      self?.updateComment()
    }
    coordinator.opened = { [weak self] in self?.preview?.selectedCommentID.value = $0 }
    comment.invoke = { [weak self] in if let self, let selection { preview?.comment?(selection) } }
    zoom.reset.invoke = { [weak self] in self?.setScale(1) }
    zoom.increase.invoke = { [weak self] in if let self { setScale(min(PDFPreviewView.maximumScale, scale + PDFPreviewView.scaleStep)) } }
    zoom.decrease.invoke = { [weak self] in if let self { setScale(max(PDFPreviewView.minimumScale, scale - PDFPreviewView.scaleStep)) } }
  }
  func show(_ next: PDFPreviewView) {
    if preview?.data != next.data || preview?.truncated != next.truncated {
      if let old = view.document { coordinator.draw([], on: old) }
      (selection, size, scale, view.document) = (nil, nil, 1, next.truncated ? nil : PDFDocument(data: next.data))
    }
    preview = next
    let ready = view.document != nil
    display([view, count, toolbar], when: ready)
    display(banner, when: next.truncated)
    display(note, when: !ready)
    guard let document = view.document else {
      if next.truncated { banner.show(PDFPreviewView.truncatedBanner) }
      note.value = next.truncated ? "PDF is too large to preview (truncated by the server)." : "Unable to render PDF."
      return
    }
    let pages = document.pageCount, canComment = next.review?.canComment == true && next.comment != nil
    (count.value, coordinator.path) = (pages > 0 ? "\(pages) page\(pages == 1 ? "" : "s")" : "", next.path)
    coordinator.draw(next.marks, on: document)
    updateComment()
    updateZoom()
    toolbar.use(context)
    toolbar.show((canComment ? [comment as NativeView] : []) + zoom.buttons)
  }
  private func updateComment() {
    comment.isEnabled = context.isEnabled && selection != nil
    comment.setHelp(selection == nil ? "Select text to comment on it" : "Add a comment")
  }
  private func setScale(_ next: Double) {
    (scale, size) = (next, nil)
    updateZoom()
    requestLayout()
  }
  private func updateZoom() { zoom.show(scale, minimum: PDFPreviewView.minimumScale, maximum: PDFPreviewView.maximumScale, enabled: context.isEnabled) }
  override func placeContents() {
    let width = bounds.width
    guard view.document != nil else {
      let height = preview?.truncated == true ? banner.height(for: width) : 0, noteHeight = note.height(for: max(1, width - 48))
      banner.place(x: 0, y: 0, width: width, height: height)
      note.place(x: 24, y: max(height, (bounds.height + height - noteHeight) / 2), width: width - 48, height: noteHeight)
      return
    }
    let available = max(1, width - 24), compact = toolbar.preferredWidth + count.intrinsicContentSize.width + 8 > available
    let toolbarWidth = min(toolbar.preferredWidth, available), (controlsHeight, titleHeight) = (toolbar.height(for: toolbarWidth), count.intrinsicContentSize.height)
    let total = compact ? controlsHeight + titleHeight + 4 : max(controlsHeight, titleHeight)
    position(count, leading: 12, top: compact ? 6 : 6 + floor((total - titleHeight) / 2), width: compact ? available : available - 8 - toolbarWidth, height: titleHeight)
    position(toolbar, leading: width - 12 - toolbarWidth, top: 6 + total - controlsHeight, width: toolbarWidth, height: controlsHeight)
    view.place(x: 0, y: total + 12, width: width, height: bounds.height - total - 12)
    if size != view.bounds.size && view.bounds.width > 0 && view.bounds.height > 0 {
      (size, view.autoScales) = (view.bounds.size, scale == 1)
      if scale != 1 { view.scaleFactor = view.scaleFactorForSizeToFit * scale }
    }
  }
}
final class PreviewZoomButtons {
  let reset = WorkspaceButton("100%"), decrease = WorkspaceButton("Zoom Out", symbol: "minus.magnifyingglass", iconOnly: true)
  let increase = WorkspaceButton("Zoom In", symbol: "plus.magnifyingglass", iconOnly: true)
  var buttons: [NativeView] { [reset, decrease, increase] }
  func show(_ scale: Double, minimum: Double, maximum: Double, enabled: Bool) {
    reset.rename("\(Int((scale * 100).rounded()))%")
    reset.identify(nil, label: "Reset zoom")
    reset.setToolTip("Reset zoom")
    (reset.isEnabled, decrease.isEnabled, increase.isEnabled) = (enabled && scale != 1, enabled && scale > minimum, enabled && scale < maximum)
  }
}
private struct PDFCommentMark: Hashable { let commentID: String, mark: PdfMark, isSelected: Bool }
@MainActor final class PDFCommentCoordinator {
  private static let markPrefix = "omnigent.comment."
  var selected: (FileTextSpan?) -> Void = { _ in }, opened: (String) -> Void = { _ in }, path = ""
  private var drawn: [PDFCommentMark: [PDFAnnotation]] = [:], observers: [any NSObjectProtocol] = []
  isolated deinit { for observer in observers { NotificationCenter.default.removeObserver(observer) } }
  func observe(_ view: PDFView) {
    let center = NotificationCenter.default
    observers = [
      center.addObserver(forName: .PDFViewSelectionChanged, object: view, queue: .main) { [weak self, weak view] _ in
        MainActor.assumeIsolated { if let self, let view { self.selected(Self.span(view.currentSelection, in: view.document, path: self.path)) } }
      },
      center.addObserver(forName: .PDFViewAnnotationHit, object: view, queue: .main) { [weak self] note in
        let id = (note.userInfo?["PDFAnnotationHit"] as? PDFAnnotation)?.userName
        MainActor.assumeIsolated { if let id, id.hasPrefix(Self.markPrefix) { self?.opened(String(id.dropFirst(Self.markPrefix.count))) } }
      },
    ]
  }
  fileprivate func draw(_ marks: [PDFCommentMark], on document: PDFDocument) {
    let wanted = Set(marks)
    for (mark, annotations) in drawn where !wanted.contains(mark) {
      for annotation in annotations { annotation.page?.removeAnnotation(annotation) }
      drawn[mark] = nil
    }
    for mark in marks where drawn[mark] == nil {
      guard let page = document.page(at: mark.mark.page - 1) else { continue }
      let box = page.bounds(for: .cropBox)
      drawn[mark] = mark.mark.rects.map { rect in
        let annotation = PDFAnnotation(bounds: Self.pageRect(rect, in: box), forType: .highlight, withProperties: nil)
        (annotation.color, annotation.userName) = (NativeColor.systemYellow.withAlphaComponent(mark.isSelected ? 0.6 : 0.3), Self.markPrefix + mark.commentID)
        page.addAnnotation(annotation)
        return annotation
      }
    }
  }
  static func pageRect(_ rect: CGRect, in box: CGRect) -> CGRect {
    CGRect(x: box.minX + rect.minX * box.width, y: box.maxY - rect.maxY * box.height, width: rect.width * box.width, height: rect.height * box.height)
  }
  static func fraction(_ bounds: CGRect, in box: CGRect) -> CGRect? {
    guard box.width > 0, box.height > 0, bounds.width > 0, bounds.height > 0 else { return nil }
    return CGRect(x: (bounds.minX - box.minX) / box.width, y: (box.maxY - bounds.maxY) / box.height, width: bounds.width / box.width, height: bounds.height / box.height)
  }
  static func span(_ selection: PDFSelection?, in document: PDFDocument?, path: String) -> FileTextSpan? {
    guard let selection, let document, let page = selection.pages.first, let text = selection.string, !text.trimmed.isEmpty else { return nil }
    let box = page.bounds(for: .cropBox)
    let rects = selection.selectionsByLine().compactMap { $0.pages.contains(page) ? fraction($0.bounds(for: page), in: box) : nil }
    return rects.isEmpty ? nil : .pdf(text, mark: PdfMark(page: document.index(for: page) + 1, rects: rects), path: path)
  }
}
struct ModelPreviewView: SurfaceScreen {
  let format: ModelFormat, data: Data, truncated: Bool
  func render(in surface: ModelPane) { surface.show(self) }
  static func fileExtension(_ format: ModelFormat) -> String { format == .stl ? "stl" : format == .threeMf ? "3mf" : "obj" }
  static func canRead(_ format: ModelFormat) -> Bool { MDLAsset.canImportFileExtension(fileExtension(format)) }
  static func scene(_ data: Data, format: ModelFormat) -> SCNScene? {
    let url = FileManager.default.temporaryDirectory.appending(path: "omnigent-model-\(UUID().uuidString).\(fileExtension(format))")
    defer { try? FileManager.default.removeItem(at: url) }
    guard (try? data.write(to: url)) != nil else { return nil }
    let asset = MDLAsset(url: url)
    guard asset.count >= 1 else { return nil }
    asset.loadTextures()
    let scene = SCNScene(mdlAsset: asset)
    if format == .stl {
      let material = SCNMaterial()
      (material.lightingModel, material.metalness.contents, material.roughness.contents, material.diffuse.contents) = (.physicallyBased, 0.1, 0.6, NativeColor.systemGray)
      for node in meshes(in: scene) { node.geometry?.materials = [material] }
    }
    return scene
  }
  static func meshes(in scene: SCNScene) -> [SCNNode] {
    var (pending, meshes) = ([scene.rootNode], [SCNNode]())
    while let node = pending.popLast() {
      if node.geometry != nil { meshes.append(node) }
      pending += node.childNodes
    }
    return meshes
  }
}
final class ModelPane: WorkspaceSurface {
  private let note = WorkspaceLabel(secondary: true), progress = LoadingCaptionView(title: "Loading 3D model\u{2026}")
  private var sceneView: SCNView?, pending: Task<Void, Never>?, previous: ModelPreviewView?
  override init(frame: CGRect) {
    super.init(frame: frame)
    note.align(.center)
    note.identify("workspace.model.note")
  }
  isolated deinit { pending?.cancel() }
  func show(_ model: ModelPreviewView) {
    guard previous?.data != model.data || previous?.format != model.format || previous?.truncated != model.truncated else { return }
    previous = model
    pending?.cancel()
    installChild(\.sceneView, nil)
    remove([progress, note])
    if model.truncated { failure("3D model is too large to preview (truncated by the server).") }
    else if !ModelPreviewView.canRead(model.format) { failure("This 3D format can\u{2019}t be previewed here. Download the file to open it.") }
    else {
      addSubview(progress)
      pending = Task { [weak self] in
        guard !Task.isCancelled, let self else { return }
        progress.removeFromSuperview()
        guard let scene = ModelPreviewView.scene(model.data, format: model.format) else {
          failure("Unable to render this 3D model.")
          return
        }
        let view = SCNView()
        (view.scene, view.autoenablesDefaultLighting, view.allowsCameraControl, view.backgroundColor, view.antialiasingMode) = (scene, true, true, .clear, .multisampling4X)
        view.identify("workspace.model", label: "3D model")
        installChild(\.sceneView, view)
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
    let width = max(1, bounds.width - 48), height = note.height(for: width)
    note.place(x: 24, y: (bounds.height - height) / 2, width: width, height: height)
  }
}
