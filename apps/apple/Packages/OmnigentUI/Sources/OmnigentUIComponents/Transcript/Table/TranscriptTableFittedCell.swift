#if os(macOS)
  import AppKit
  import OmnigentPlatform

  final class TranscriptTableFittedCell: NativeLayoutView, TranscriptTableCell {
    private(set) var shown: TranscriptTableShown?
    private(set) var kind: TranscriptTableCellKind?
    var idealSizeChanged: ((any TranscriptTableCell) -> Void)?
    private let contents = TranscriptPieceSlot(frame: .zero)
    private let environment: TranscriptCollectionRowEnvironment
    private var measured: CGFloat?

    init(environment: TranscriptTableEnvironment) {
      self.environment = TranscriptCollectionRowEnvironment(environment)
      super.init(frame: .zero)
      attachmentDidChange = { [environment = self.environment] in environment.setMounted($0) }
      addSubview(contents)
      contents.sizeChanged = { [weak self] in
        guard let self, let previous = self.measured else { return }
        let height = self.contents.size().height
        guard previous != height else { return }
        self.measured = height
        self.idealSizeChanged?(self)
      }
    }

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      environment.prepare()
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      guard next != shown else { return }
      let reuse = shown?.id == row.id
      shown = next
      kind = .hosted(row.kind)
      measured = nil
      contents.show(row, width: width, reuse: reuse) { [environment] in environment.values }
    }

    var idealHeight: CGFloat {
      if let measured { return measured }
      let height = contents.size().height
      measured = height
      return height
    }

    func settle() {}
  }
#endif
