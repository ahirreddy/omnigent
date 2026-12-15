#if os(macOS)
  import AppKit
  import OmnigentPlatform

  /// Image measurements belong to one transcript and reader. The reader keeps the file bytes.
  @MainActor
  final class TranscriptTableImageSizes {
    struct Key: Hashable {
      var row: String
      var version: Int
      var piece: Int
    }

    enum Outcome {
      case loaded(MacChatImageView.Geometry)
      case failed(String)
    }

    private final class Entry { var outcome: Outcome? }
    private var outcomes = BoundedCache<Key, Entry>(limit: 64)
    private var reader: WorkspaceFileLinks?
    private var viewer: WorkspaceFileLinks?
    private var scope: WorkspaceFileLinks.Scope?
    private var failureSizer: TranscriptTableBlockView?
    private(set) var generation = 0

    func refreshScope(_ values: NativeViewContext) -> Bool {
      let reader = values.workspaceImageLinks
      let scope = reader?.scope
      guard self.reader !== reader || viewer !== values.workspaceFileLinks || self.scope != scope
      else { return false }
      self.reader = reader
      self.scope = scope
      viewer = values.workspaceFileLinks
      outcomes = BoundedCache(limit: 64)
      failureSizer = nil
      generation += 1
      return true
    }

    func store(_ outcome: Outcome, for key: Key) {
      outcomes.value(for: key) { Entry() }.outcome = outcome
    }

    func geometry(for key: Key) -> MacChatImageView.Geometry? {
      guard case .loaded(let geometry) = outcomes.cached(key)?.outcome else { return nil }
      return geometry
    }

    func height(
      for block: MarkdownBlock, key: Key, width: CGFloat, environment: TranscriptTableEnvironment
    ) -> CGFloat? {
      guard TranscriptTableImageView.Image(block) != nil else { return nil }
      if case .failed(let reason) = outcomes.cached(key)?.outcome {
        let sizer = failureSizer ?? TranscriptTableBlockView.make(environment: environment)
        failureSizer = sizer
        sizer.show(block, piece: key.piece, width: width, imageFailure: reason)
        return sizer.idealHeight
      }
      return MacChatImageView.size(geometry(for: key), width: width).height
    }
  }
#endif
