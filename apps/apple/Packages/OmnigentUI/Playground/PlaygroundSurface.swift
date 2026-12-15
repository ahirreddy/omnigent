import OmnigentPlatform
import OmnigentRemoteBrowser
import OmnigentUIComponents
import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Owns the native controls and fixture data of a single playground window.
final class PlaygroundSurface: NativeSlot {
  var commands: @MainActor (NativeViewContext?) -> Void = { _ in }
  private let model: PlaygroundModel?
  private let gallery: GalleryLaunchOptions?
  private lazy var workspace = PlaygroundWorkspace()

  init(model: PlaygroundModel?, gallery: GalleryLaunchOptions?) {
    self.model = model
    self.gallery = gallery
    super.init(frame: .zero)
    #if os(iOS)
      registerForTraitChanges([
        UITraitUserInterfaceStyle.self, UITraitHorizontalSizeClass.self,
        UITraitPreferredContentSizeCategory.self, UITraitLayoutDirection.self,
      ]) { (root: Self, _: UITraitCollection) in
        root.refresh()
      }
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  #if os(macOS)
    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      if content != nil { refresh() }
    }
  #endif

  func refresh() {
    var context = NativeViewContext(view: self)
    context.workspaceCommands = { [weak self] in self?.commands($0) }
    context.remoteBrowserPreview = { PlaygroundBrowserSample() }
    if let gallery {
      let page = GalleryCatalogView(options: gallery)
      if let content {
        page.update(content, in: context)
      } else {
        content = page.makeView(in: context)
      }
    } else if let model {
      let page = PlaygroundView(model: model, workspace: { [workspace] in workspace.slots })
      if let content {
        page.update(content, in: context)
      } else {
        content = page.makeView(in: context)
      }
    }
  }
}

/// Attach to the recorded fixture only while the selected example actually shows it.
private final class PlaygroundBrowserSample: NativeSlot {
  private var controller: RemoteBrowserTabController?

  override init(frame: CGRect) {
    super.init(frame: frame)
    attachmentDidChange = { [weak self] attached in self?.setAttached(attached) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func setAttached(_ attached: Bool) {
    if attached {
      guard controller == nil else { return }
      let tab = RemoteBrowserTabController.fixture(id: "btab_\(UUID().uuidString)")
      controller = tab
      containingController?.addChild(tab)
      content = tab.view
      #if os(iOS)
        tab.didMove(toParent: tab.parent)
      #endif
    } else if let controller {
      #if os(iOS)
        controller.willMove(toParent: nil)
      #endif
      content = nil
      controller.removeFromParent()
      let store = controller.store
      store.detach()
      Task {
        try? await FixtureRemoteBrowser.shared.closeTab(
          sessionID: store.sessionID, tabID: store.tabID)
      }
      self.controller = nil
    }
  }
}

/// Files, Changes and Search share the same document list and selection.
private final class PlaygroundWorkspace {
  private let browser = WorkspaceBrowserModel(source: SampleWorkspaceDataSource())

  private lazy var files: NativeView = {
    let tree = FileTreeView(
      model: browser.tree, source: browser.source, actions: .none,
      openFile: { [browser] file in
        Task { await browser.open(.file(path: file.path, line: nil)) }
      })
    return ContentLoad(tree.makeView()) { [browser] _ in
      await WorkspaceGallery.prepare(browser.tree)
    }
  }()

  private lazy var changes: NativeView = {
    let changes = ChangedFilesList(
      model: browser.changes, source: browser.source, actions: .none,
      onOpen: { [browser] file in
        Task { await browser.open(.diff(path: file.path)) }
      })
    return ContentLoad(changes.makeView()) { [browser] _ in await browser.changes.reload() }
  }()

  private lazy var search = ContentSearchPanel(
    model: browser.search, source: browser.source, actions: .none,
    onOpen: { [browser] match in
      Task { await browser.open(.file(path: match.path, line: match.line)) }
    }
  ).makeView()

  private lazy var viewer = WorkspaceDocumentView(model: browser).makeView()

  var slots: WorkspaceSlots {
    WorkspaceSlots(files: files, changes: changes, search: search, documents: documents)
  }

  private var documents: InspectorDocuments {
    let browser = browser
    return InspectorDocuments(
      tabs: browser.openDocuments.map { document in
        InspectorDocumentTab(
          id: document.tabID, title: WorkspacePaths.name(of: document.path),
          detail: document.path, systemImage: "doc.text")
      },
      selected: browser.document?.tabID,
      select: { id in
        guard let document = browser.openDocuments.first(where: { $0.tabID == id }) else { return }
        Task { await browser.open(document) }
      },
      close: { id in
        guard let document = browser.openDocuments.first(where: { $0.tabID == id }) else { return }
        Task { await browser.close(document) }
      },
      showPanel: { browser.hideDocument() },
      content: viewer)
  }
}
