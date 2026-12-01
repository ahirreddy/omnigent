#if os(macOS) || os(iOS)
  import SwiftUI

  /// An open fold’s steps, shared by the native transcript cells.
  struct TranscriptTableFoldItemsRoot: View {
    var id: String?
    var items: [TranscriptItem]
    var decorations: [String: MessageDecoration]
    var width: CGFloat
    let environment: TranscriptTableEnvironment

    var body: some View {
      let values = environment.values
      WorkedFoldItems(items: items, decorations: decorations)
        // A view reused for another fold starts its items' view state afresh.
        .id(id)
        .frame(width: max(0, width), alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .transformEnvironment(\.self) { own in
          if let values { own = values }
        }
    }
  }
#endif
