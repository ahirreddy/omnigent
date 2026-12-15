#if os(macOS)
  import AppKit
  import OmnigentPlatform

  enum MacStackedCellKind: String {
    case unified, split, context, review

    init(_ row: StackedDiffRow) {
      switch row {
      case .line: self = .unified
      case .split: self = .split
      case .gap, .hunk: self = .context
      default: self = .review
      }
    }

    func makeView() -> NSView {
      switch self {
      case .unified: MacStackedCodeCell(face: MacPatchLineView())
      case .split: MacStackedCodeCell(face: PatchPair())
      case .context: MacStackedContextCell()
      case .review: MacStackedReviewCell()
      }
    }
  }

  final class MacStackedCodeCell: NSTableCellView {
    private let face: NSView
    private lazy var height = heightAnchor.constraint(equalToConstant: WorkspaceTheme.lineHeight)

    var sourceWidth: CGFloat? { (face as? MacPatchLineView)?.measuredSourceWidth }

    init(face: NSView) {
      self.face = face
      super.init(frame: .zero)
      face.autoresizingMask = [.width, .height]
      addSubview(face)
      height.isActive = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) {
      fatalError("init(coder:) is unavailable")
    }

    func show(_ row: StackedDiffRow, model: StackedDiffPage, environment: NativeViewContext) {
      let rtl = environment.layoutDirection == .rightToLeft
      let scheme = environment.colorScheme
      switch row {
      case .line(let path, let hunk, let line, let highlight):
        guard let face = face as? MacPatchLineView else { return }
        let compact = DiffGutter.isCompact(model.width)
        face.updateReview(model.review(line: line, path: path, hunk: hunk))
        face.show(
          .unified(line, compact: compact), highlight: highlight, scheme: scheme, rightToLeft: rtl)
      case .split(let path, let hunk, let left, let right, let highlight):
        guard let pair = face as? PatchPair else { return }
        pair.left.updateReview(model.review(left, side: .old, path: path, hunk: hunk))
        pair.right.updateReview(model.review(right, side: .new, path: path, hunk: hunk))
        pair.show(left, right, scheme: scheme, rightToLeft: rtl, highlight: highlight)
      default: return
      }
      if height.constant != WorkspaceTheme.lineHeight {
        height.constant = WorkspaceTheme.lineHeight
      }
      face.frame = bounds
    }
  }

  final class MacStackedReviewCell: NSTableCellView {
    private let review = StackedReviewRow(frame: .zero)
    private lazy var height = heightAnchor.constraint(equalToConstant: 1)
    private var viewport: CGFloat = 0

    override init(frame: CGRect) {
      super.init(frame: frame)
      addSubview(review)
      height.isActive = true
      review.sizeDidChange = { [weak self] in self?.measure() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ entry: StackedDiffEntry, model: StackedDiffPage, environment: NativeViewContext) {
      viewport = model.width
      review.show(entry, model: model, context: environment)
      measure()
    }

    private func measure() {
      let size = review.preferredSize(in: .init(width: viewport))
      if height.constant != size.height { height.constant = max(1, size.height) }
      needsLayout = true
    }

    override func layout() {
      super.layout()
      let width = min(viewport, bounds.width)
      review.place(
        x: review.rtl ? bounds.width - width : 0, y: 0, width: width, height: bounds.height)
    }
  }
#endif
