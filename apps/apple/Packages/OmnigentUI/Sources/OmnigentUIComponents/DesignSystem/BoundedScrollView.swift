import SwiftUI

/// A vertical scroll view that is only as tall as its content, up to `maxHeight`. On the Mac it
/// is an ``InnerScrollView``: at its top or bottom, a scroll that starts over it moves the list
/// around it.
struct BoundedScrollView<Content: View>: View {
  let maxHeight: CGFloat
  @ViewBuilder var content: Content

  var body: some View {
    #if os(macOS)
      InnerScrollHost(axis: .vertical, maxHeight: maxHeight, content: content)
    #else
      ScrollView { content }
        .scrollBounceBehavior(.basedOnSize)
        // Ask for the content's ideal height after capping the scroll viewport.
        .frame(maxHeight: maxHeight)
        .fixedSize(horizontal: false, vertical: true)
    #endif
  }
}
