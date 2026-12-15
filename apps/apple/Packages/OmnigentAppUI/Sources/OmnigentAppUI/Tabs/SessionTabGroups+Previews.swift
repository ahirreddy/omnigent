import OmnigentPlatform
import OmnigentUIComponents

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
