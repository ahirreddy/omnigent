#if os(macOS)
  import AppKit
  import SwiftUI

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

    func show(_ row: StackedDiffRow, model: MacStackedDiffTable, environment: EnvironmentValues) {
      let rtl = environment.layoutDirection == .rightToLeft
      let scheme = environment.colorScheme
      switch row {
      case .line(let path, let hunk, let line, let highlight):
        guard let face = face as? MacPatchLineView else { return }
        let compact = DiffGutter.isCompact(model.width)
        let width = (compact ? DiffGutter.compactWidth : DiffGutter.width * 2) + 8
        face.updateReview(
          PatchLineReview(
            anchor: DiffLineAnchor.of(line, path: path), hunk: hunk, gutter: width,
            annotations: model.content.annotations))
        face.show(
          .unified(line, compact: compact), highlight: highlight, scheme: scheme, rightToLeft: rtl)
      case .split(let path, let hunk, let left, let right, let highlight):
        guard let pair = face as? PatchPair else { return }
        func review(_ cell: SplitCell?, side: DiffLineAnchor.Side) -> PatchLineReview? {
          PatchLineReview(
            anchor: cell.map { DiffLineAnchor(path: path, side: side, line: $0.number) },
            hunk: hunk, gutter: 52, annotations: model.content.annotations)
        }
        pair.left.updateReview(review(left, side: .old))
        pair.right.updateReview(review(right, side: .new))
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
    private let host = NSHostingView(rootView: AnyView(EmptyView()))

    override init(frame: NSRect) {
      super.init(frame: frame)
      host.sizingOptions = [.intrinsicContentSize]
      host.translatesAutoresizingMaskIntoConstraints = false
      addSubview(host)
      NSLayoutConstraint.activate([
        host.leadingAnchor.constraint(equalTo: leadingAnchor),
        host.topAnchor.constraint(equalTo: topAnchor),
        host.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) {
      fatalError("init(coder:) is unavailable")
    }

    func show(_ entry: StackedDiffEntry, model: MacStackedDiffTable, environment: EnvironmentValues)
    {
      host.rootView = AnyView(
        StackedDiffRowView(
          row: entry.row, content: model.content, actions: model.actions, split: model.split,
          width: model.width
        )
        .textSelection(.enabled)
        .frame(width: model.width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .id(entry.id)
        .environment(\.self, environment))
    }
  }
#endif
