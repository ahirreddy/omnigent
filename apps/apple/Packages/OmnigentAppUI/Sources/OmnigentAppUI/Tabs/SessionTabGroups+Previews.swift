import OmnigentUIComponents
import SwiftUI

#if os(iOS)
  extension SessionTabGroups {
    /// The restored server and viewer determine which pictures may be retained.
    func replacePreviewScope() {
      previews.invalidate()
      previews = TabPreviewCapture(enabled: savedTabAccount != nil)
      for group in groups.values { group.previews = previews }
    }
  }
#endif

extension View {
  /// Marks the visible pane for the phone or tablet overview.
  @ViewBuilder func tabOverviewSource(for tab: AppTab, in groups: SessionTabGroups) -> some View {
    #if os(iOS)
      tabPreviewSource(
        tab.id,
        allowed: tab.content.kind.allowsOverviewPicture
          && tab.content.conversationID.map { groups.viewMode($0) != .terminal } != false)
    #else
      self
    #endif
  }
}
