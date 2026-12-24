import Foundation
public import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A folder on a host and the folders in it (the core's `HostDirectoryListing`).
public typealias FolderListing = OmnigentCoreFFI.HostDirectoryListing

nonisolated extension HostDirectoryListing {
  /// One folder entry (the core's `CreationWorkspace`).
  public typealias Entry = CreationWorkspace

  /// Folders in it.
  public var folders: [CreationWorkspace] {
    get { directories }
    set { directories = newValue }
  }

  /// Creates a listing.
  public init(path: String?, parent: String?, folders: [CreationWorkspace]) {
    self.init(path: path, parent: parent, directories: folders)
  }

  /// The folders to offer: dot folders stay out of the way unless the listing is inside one.
  var visibleFolders: [Entry] {
    if let path, Self.isInDotFolder(path) { return folders }
    return folders.filter { !$0.name.hasPrefix(".") }
  }

  /// Whether `path` runs through a dot folder, as `~/.claude/worktrees/x` does.
  static func isInDotFolder(_ path: String) -> Bool {
    path.split(separator: "/").contains { $0.hasPrefix(".") && $0 != "." && $0 != ".." }
  }
}

/// Why a host folder could not be read; shown as is.
nonisolated public struct FolderBrowseError: Error, Hashable, Sendable {
  /// The message.
  public var message: String

  /// Creates a browse error with the display message.
  public init(message: String) { self.message = message }
}

/// The web's workspace picker: browse the host's folders from its home or a typed path, then
/// choose one. The host's filesystem, not this Mac's.
struct FolderBrowserView {
  let initialPath: String?
  let load: @MainActor (String?) async -> Result<FolderListing, FolderBrowseError>
  let choose: @MainActor (String) -> Void
  let cancel: @MainActor () -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    HostFolderBrowser(self, in: context)
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? HostFolderBrowser)?.update(self, in: context)
  }
}

private final class HostFolderBrowser: NativeSlot {
  private var source: FolderBrowserView
  private var context: NativeViewContext
  private var listing: FolderBrowserPage?
  private var selection: String?
  private var error: String?
  private var pending: Task<Void, Never>?
  private let list = NativeSlot(frame: .zero)
  private let enclosingFolder: ContentAction
  private let openPath: ContentAction
  private let choose: ContentAction
  private let path: ContentField
  private let current: ContentLabel
  private var typedPath = ""
  private var chosenPath: String? { selection ?? listing?.path }

  private func pathHeader() -> NativeView {
    let header = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    enclosingFolder.invoke = { [weak self] in
      if let parent = self?.listing?.parent { self?.open(parent) }
    }
    enclosingFolder.explain("Enclosing folder")
    header.append(enclosingFolder.named("folder-browser-up"))
    path.field.identify("folder-browser-path")
    path.field.describeContent("Path")
    path.update(value: "") { [weak self] text in
      self?.typedPath = text
      self?.refreshActions()
    }
    openPath.invoke = { [weak self] in self?.openTypedPath() }
    path.onSubmit = openPath.invoke
    header.append(path, share: 1)
    header.append(openPath)
    return header
  }

  init(_ source: FolderBrowserView, in context: NativeViewContext) {
    self.context = context
    self.source = source
    enclosingFolder = ContentAction("Up", symbol: "chevron.up", iconOnly: true, in: context) {}
    openPath = ContentAction("Go", in: context) {}
    choose = ContentAction("Choose", in: context) {}
    path = ContentField("/path/on/the/host", value: "", in: context) { _ in }
    current = contentLabel("", font: context.font(.caption1), color: .secondaryText, lines: 1)
    super.init(frame: .zero)
    let stack = NativeStack(
      .vertical, spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.extraLarge))
    stack.append(contentLabel("Choose a Folder", font: context.font(.title2, weight: .semibold)))
    let header = pathHeader()
    stack.append(header)
    stack.append(list, share: 1)
    let footer = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    current.lineBreakMode = .byTruncatingMiddle
    footer.append(current, share: 1)
    let cancel = ContentAction("Cancel", in: context) { [weak self] in self?.source.cancel() }
    choose.invoke = { [weak self] in
      guard let self, let chosenPath, pending == nil, error == nil else { return }
      self.source.choose(chosenPath)
    }
    #if os(macOS)
      cancel.keyEquivalent = "\u{1b}"
      choose.keyEquivalent = "\r"
    #endif
    footer.append(cancel)
    footer.append(choose.named("folder-browser-choose"))
    stack.append(footer)
    content = stack
    attachmentDidChange = { [weak self] attached in
      guard let self else { return }
      if attached {
        if listing == nil, pending == nil { open(self.source.initialPath) }
      } else {
        pending?.cancel()
        pending = nil
      }
    }
    refreshActions()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func update(_ next: FolderBrowserView, in context: NativeViewContext) {
    let changed = source.initialPath != next.initialPath
    source = next
    self.context = context
    if changed { open(next.initialPath) }
  }

  private func refreshActions() {
    current.setContent(chosenPath ?? "")
    choose.isEnabled = chosenPath != nil && pending == nil && error == nil
    enclosingFolder.isEnabled = listing?.parent != nil && pending == nil
    openPath.isEnabled = typedPath.hasPrefix("/") && pending == nil
  }

  private func openTypedPath() {
    let target = typedPath.trimmingCharacters(in: .whitespacesAndNewlines)
    if target.hasPrefix("/") { open(target) }
  }

  private func open(_ path: String?) {
    pending?.cancel()
    let trimmed = path?.trimmingCharacters(in: .whitespacesAndNewlines)
    let target = trimmed?.isEmpty == true ? nil : trimmed
    list.content = LoadingCaptionView(title: "Reading folder…")
    error = nil
    pending = Task { [weak self, load = source.load] in
      let result = await load(target)
      guard let self, !Task.isCancelled else { return }
      pending = nil
      switch result {
      case .success(let value):
        let page = FolderBrowserPage(value)
        listing = page
        selection = nil
        typedPath = page.path ?? ""
        self.path.update(value: typedPath) { [weak self] text in
          self?.typedPath = text
          self?.refreshActions()
        }
        list.content =
          page.folders.isEmpty
          ? contentCaption("No Folders", symbol: "folder", in: context)
          : HostFolderList(
            page: page,
            select: { [weak self] chosen in
              self?.selection = chosen
              self?.refreshActions()
            }, open: { [weak self] in self?.open($0) }
          ).makeView(in: context)
      case .failure(let failure):
        error = failure.message
        list.content = contentCaption(
          "Cannot Read Folder\n\(failure.message)", symbol: "exclamationmark.triangle",
          in: context, color: Theme.failure.resolve(in: context))
      }
      refreshActions()
    }
    refreshActions()
  }
}

/// The visible entries of one completed host directory read.
final class FolderBrowserPage {
  let path: String?
  let parent: String?
  let folders: [FolderListing.Entry]

  init(_ listing: FolderListing) {
    path = listing.path
    parent = listing.parent
    folders = listing.visibleFolders
  }

  subscript(index: Int) -> FolderListing.Entry? {
    folders.indices.contains(index) ? folders[index] : nil
  }
}

struct HostFolderList: NativeControlConfiguration {
  let page: FolderBrowserPage?
  let select: (String?) -> Void
  let open: (String) -> Void

  typealias Coordinator = Void
  typealias Control = HostFolderListView

  func makeControl(context: Context) -> HostFolderListView { HostFolderListView(frame: .zero) }
  func refresh(_ view: HostFolderListView, context: Context) { view.update(self) }
}

/// Cross-platform folder list backed by ``NativeListView``.
final class HostFolderListView: NativeLayoutView {
  let list: NativeListView<Int, String>
  private var source: HostFolderList?
  private var entriesByPath: [String: FolderListing.Entry] = [:]

  override init(frame: CGRect) {
    #if os(macOS)
      list = NativeListView(style: .inset, scrolls: true, rowHeight: .fixed(24))
    #else
      list = NativeListView(style: .plain, scrolls: true, rowHeight: .fixed(44))
    #endif
    super.init(frame: frame)

    list.selectionMode = .single(allowsEmpty: true)
    list.activationPolicy = .doubleClick
    list.activatesOnReturn = true
    list.onSelectionChanged = { [weak self] selected in
      self?.source?.select(selected.first)
    }
    list.onActivate = { [weak self] path, _ in
      self?.source?.open(path)
    }

    list.tableView.configureAccessibility(label: "Folders")
    list.makeRow = { _ in FolderRowView(frame: .zero) }
    list.configureRow = { [weak self] view, path, _ in
      guard let cell = view as? FolderRowView, let entry = self?.entriesByPath[path] else { return }
      cell.show(entry)
    }

    addSubview(list)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func update(_ next: HostFolderList) {
    let previous = source?.page
    source = next
    guard previous !== next.page else { return }
    let folders = next.page?.folders ?? []
    entriesByPath = Dictionary(
      folders.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
    list.setSelection([])
    list.apply(rows: folders.map(\.path), forceReload: true)
    list.scrollToTop()
  }

  override func arrange(in rect: CGRect) {
    list.place(in: rect)
  }
}

private final class FolderRowView: NativeLayoutView {
  private let row = NativeStack(
    .horizontal, spacing: Theme.Spacing.small,
    insets: .init(horizontal: Theme.Spacing.small, vertical: 0), alignment: .center)
  private let label = NativeLabel("", lines: 1)

  override init(frame: CGRect) {
    super.init(frame: frame)
    row.append(NativeIcon(symbol: "folder", pointSize: 15, tintColor: .controlAccent))
    row.append(label, share: 1)
    row.append(NativeIcon(symbol: "chevron.right", pointSize: 11, tintColor: .tertiaryLabel))
    addSubview(row)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(_ entry: FolderListing.Entry) {
    label.value = entry.name
    identify("folder-browser-row-\(entry.name)")
  }

  override func arrange(in rect: CGRect) { row.place(in: rect) }
}
