import OmnigentPlatform

@MainActor
enum AssistiveClientNotice {
  private(set) static var isWritten = false

  static func write(usesTable: Bool = false) {
    guard !isWritten else { return }
    isWritten = true
    HangLog.write(
      usesTable
        ? "transcript table: assistive access uses text for offscreen rows"
        : "transcript: an assistive client reads the window, every row is built")
  }
}

/// One folded segment: a plain item, or a Worked fold.
struct TurnSegmentView: Equatable {
  let entry: SegmentEntry

  func makeView(in context: NativeViewContext) -> NativeView {
    switch entry.segment {
    case .item(let item):
      TranscriptItemView(item: item, decorations: entry.decorations).makeView(in: context)
    case .worked(_, _, let items, let isLive):
      WorkedFold(
        items: items, isLive: isLive, duration: entry.duration, decorations: entry.decorations
      ).makeView(in: context)
    }
  }
}
