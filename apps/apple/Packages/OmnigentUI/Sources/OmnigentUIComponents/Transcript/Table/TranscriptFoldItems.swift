#if os(macOS) || os(iOS)
  import OmnigentPlatform
  #if os(macOS)
    import AppKit
  #else
    import UIKit
  #endif

  /// An open fold’s steps, shared by the native transcript cells.
  struct TranscriptTableFoldItemsRoot: TranscriptTablePieceContent {
    var id: String?
    var items: [TranscriptItem]
    var decorations: [String: MessageDecoration]
    var width: CGFloat
    let environment: TranscriptTableEnvironment

    func makeView(reusing previous: NativeView?) -> NativeView {
      let context = environment.values ?? NativeViewContext()
      return WorkedFoldItems(items: items, decorations: decorations).makeView(in: context)
    }
  }
#endif
