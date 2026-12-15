import ModelIO
import OmnigentPlatform
import SceneKit
import SceneKit.ModelIO

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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
