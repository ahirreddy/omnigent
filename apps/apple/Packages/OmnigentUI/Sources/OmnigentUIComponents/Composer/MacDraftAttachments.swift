#if os(macOS)
  import AppKit
  import OmnigentPlatform

  extension DraftAttachmentStrip: NativeControlConfiguration {
    typealias Coordinator = MacDraftAttachmentSource
    func makeCoordinator() -> MacDraftAttachmentSource { MacDraftAttachmentSource() }

    typealias Control = MacDraftAttachmentScroll
    func makeControl(context: Context) -> MacDraftAttachmentScroll {
      let scroll = MacDraftAttachmentScroll()
      context.coordinator.attach(scroll.collection)
      return scroll
    }
    func refresh(_ scroll: MacDraftAttachmentScroll, context: Context) {
      context.coordinator.update(self, environment: context.environment, in: scroll)
    }
    func measure(
      _ proposal: ControlSizeLimit, control nsView: MacDraftAttachmentScroll, context: Context
    ) -> CGSize? {
      CGSize(
        width: proposal.width ?? nsView.bounds.width,
        height: context.coordinator.items?.style.stripHeight ?? 44)
    }
  }

  final class MacDraftAttachmentScroll: NSScrollView {
    let collection = NSCollectionView(frame: .zero)
    private var viewport: CGSize = .zero

    override init(frame frameRect: NSRect) {
      super.init(frame: frameRect)
      drawsBackground = false
      scrollerStyle = .overlay
      autohidesScrollers = true
      hasVerticalScroller = false
      hasHorizontalScroller = false
      let layout = NSCollectionViewFlowLayout()
      layout.scrollDirection = .horizontal
      layout.minimumLineSpacing = Theme.Spacing.small
      layout.minimumInteritemSpacing = 0
      let inset = Theme.Spacing.tiny
      layout.sectionInset = NSEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
      collection.collectionViewLayout = layout
      collection.backgroundColors = [.clear]
      collection.autoresizingMask = [.height]
      collection.register(
        MacDraftAttachmentItem.self, forItemWithIdentifier: MacDraftAttachmentItem.reuseID)
      documentView = collection
      hasHorizontalScroller = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func tile() {
      super.tile()
      let size = contentView.bounds.size
      if viewport != size {
        viewport = size
        collection.collectionViewLayout?.invalidateLayout()
      }
    }
  }

  final class MacDraftAttachmentItem: NSCollectionViewItem {
    static let reuseID = NSUserInterfaceItemIdentifier("draft-file")
    let chip = DraftAttachmentChip(frame: .zero)
    override func loadView() { view = chip }
  }

  final class MacDraftAttachmentSource: NSObject, NSCollectionViewDelegateFlowLayout {
    fileprivate var items: DraftAttachmentItems?
    private typealias Source = NSCollectionViewDiffableDataSource<Int, String>
    private var source: Source?
    private var ordered: [String] = []

    func attach(_ collection: NSCollectionView) {
      collection.delegate = self
      source = Source(collectionView: collection) { [weak self] list, path, id in
        let item = list.makeItem(withIdentifier: MacDraftAttachmentItem.reuseID, for: path)
        if let file = item as? MacDraftAttachmentItem { self?.items?.configure(file.chip, id: id) }
        return item
      }
    }

    func update(
      _ next: DraftAttachmentStrip, environment: NativeViewContext,
      in scroll: MacDraftAttachmentScroll
    ) {
      let model = items ?? DraftAttachmentItems(next, environment: environment)
      items = model
      let layoutChanged = model.update(next, environment: environment)
      let collection = scroll.collection
      if model.ids != ordered {
        ordered = model.ids
        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        snapshot.appendSections([0])
        snapshot.appendItems(ordered)
        source?.apply(snapshot, animatingDifferences: false)
      }
      if layoutChanged { collection.collectionViewLayout?.invalidateLayout() }
      for case let item as MacDraftAttachmentItem in collection.visibleItems() {
        if let id = item.chip.file?.id { model.configure(item.chip, id: id) }
      }
    }

    func collectionView(
      _ collectionView: NSCollectionView, layout: NSCollectionViewLayout,
      sizeForItemAt indexPath: IndexPath
    ) -> NSSize {
      guard let items else { return .zero }
      let width =
        collectionView.enclosingScrollView?.contentSize.width ?? collectionView.bounds.width
      return CGSize(
        width: items.width(at: indexPath.item, viewport: width),
        height: max(
          1, min(items.style.height, collectionView.bounds.height - 2 * Theme.Spacing.tiny)))
    }
  }
#endif
