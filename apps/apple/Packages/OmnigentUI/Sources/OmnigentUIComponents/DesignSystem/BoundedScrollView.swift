import CoreGraphics
import OmnigentPlatform

/// Wraps short content at its natural height and routes vertical overflow to the surrounding list.
func boundedScrollView(_ content: NativeView, maxHeight: CGFloat) -> NativeScrollPane {
  #if os(macOS)
    NativeScrollPane(
      content: content, maximumHeight: maxHeight, scrollView: InnerScrollView(frame: .zero))
  #else
    NativeScrollPane(content: content, maximumHeight: maxHeight)
  #endif
}
