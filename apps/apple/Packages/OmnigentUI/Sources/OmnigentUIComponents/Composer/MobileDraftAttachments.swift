#if os(iOS)
  import OmnigentPlatform
  import UIKit

  extension DraftAttachmentStrip: NativeControlConfiguration {
    typealias Coordinator = MobileDraftAttachmentSource
    func makeCoordinator() -> MobileDraftAttachmentSource { MobileDraftAttachmentSource() }

    typealias Control = UICollectionView
    func makeControl(context: Context) -> UICollectionView {
      let layout = DraftAttachmentFlowLayout()
      layout.scrollDirection = .horizontal
      layout.minimumLineSpacing = Theme.Spacing.small
      layout.minimumInteritemSpacing = 0
      let inset = Theme.Spacing.tiny
      layout.sectionInset = UIEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
      let view = UICollectionView(frame: .zero, collectionViewLayout: layout)
      view.backgroundColor = .clear
      view.showsHorizontalScrollIndicator = false
      view.contentInsetAdjustmentBehavior = .never
      view.register(MobileDraftAttachmentCell.self, forCellWithReuseIdentifier: "draft-file")
      context.coordinator.attach(view)
      return view
    }
    func refresh(_ view: UICollectionView, context: Context) {
      context.coordinator.update(self, environment: context.environment, in: view)
    }
    func measure(_ proposal: ControlSizeLimit, control uiView: UICollectionView, context: Context)
      -> CGSize?
    {
      CGSize(
        width: proposal.width ?? uiView.bounds.width,
        height: context.coordinator.items?.style.stripHeight ?? 44)
    }
  }

  private final class DraftAttachmentFlowLayout: UICollectionViewFlowLayout {
    override var flipsHorizontallyInOppositeLayoutDirection: Bool { true }
    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
      collectionView?.bounds.size != newBounds.size
    }
  }

  final class MobileDraftAttachmentCell: UICollectionViewCell {
    let chip = DraftAttachmentChip(frame: .zero)
    override init(frame: CGRect) {
      super.init(frame: frame)
      contentView.addSubview(chip)
      chip.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      chip.frame = contentView.bounds
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
  }

  final class MobileDraftAttachmentSource: NSObject, UICollectionViewDelegateFlowLayout {
    fileprivate var items: DraftAttachmentItems?
    private typealias Source = UICollectionViewDiffableDataSource<Int, String>
    private var source: Source?
    private var ordered: [String] = []

    func attach(_ collection: UICollectionView) {
      collection.delegate = self
      source = Source(collectionView: collection) { [weak self] list, path, id in
        let cell = list.dequeueReusableCell(withReuseIdentifier: "draft-file", for: path)
        if let file = cell as? MobileDraftAttachmentCell {
          self?.items?.configure(file.chip, id: id)
        }
        return cell
      }
    }
    func update(
      _ next: DraftAttachmentStrip, environment: NativeViewContext, in collection: UICollectionView
    ) {
      let model = items ?? DraftAttachmentItems(next, environment: environment)
      items = model
      let layoutChanged = model.update(next, environment: environment)
      if model.ids != ordered {
        ordered = model.ids
        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        snapshot.appendSections([0])
        snapshot.appendItems(ordered)
        source?.apply(snapshot, animatingDifferences: false)
      }
      if layoutChanged { collection.collectionViewLayout.invalidateLayout() }
      for case let cell as MobileDraftAttachmentCell in collection.visibleCells {
        if let id = cell.chip.file?.id { model.configure(cell.chip, id: id) }
      }
    }
    func collectionView(
      _ collectionView: UICollectionView, layout: UICollectionViewLayout,
      sizeForItemAt indexPath: IndexPath
    ) -> CGSize {
      guard let items else { return .zero }
      return CGSize(
        width: items.width(at: indexPath.item, viewport: collectionView.bounds.width),
        height: items.style.height)
    }
  }
#endif
