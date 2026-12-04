import SwiftUI

extension View {
  /// A Mac sheet's minimum size; iPhone and iPad sheets size themselves to the screen.
  func browserSheetFrame(minWidth: CGFloat, minHeight: CGFloat) -> some View {
    #if os(macOS)
      frame(minWidth: minWidth, minHeight: minHeight)
    #else
      self
    #endif
  }

  /// A Mac sheet's fixed size; iPhone and iPad sheets size themselves to the screen.
  func browserSheetFrame(width: CGFloat, height: CGFloat? = nil) -> some View {
    #if os(macOS)
      frame(width: width, height: height)
    #else
      self
    #endif
  }
}

#if os(iOS)
  /// The iPhone's bottom toolbar: back, forward, share, bookmarks and the tab menu, as in
  /// Safari, floating over the page.
  struct BrowserTouchBottomBar: View {
    let model: BrowserTabModel
    let environment: BrowserEnvironment
    @Binding var sheet: BrowserTabSheet?

    var body: some View {
      HStack(spacing: 0) {
        BrowserNavigationButton(model: model, action: .back).frame(maxWidth: .infinity)
        BrowserNavigationButton(model: model, action: .forward).frame(maxWidth: .infinity)
        BrowserShareButton(model: model).frame(maxWidth: .infinity)
        Button("Bookmarks", systemImage: "book") { sheet = .bookmarks }
          .frame(maxWidth: .infinity)
          .accessibilityIdentifier("browser.bookmarks")
        BrowserTabMenu(model: model, environment: environment, sheet: $sheet)
          .frame(maxWidth: .infinity)
      }
      .labelStyle(.iconOnly)
      .buttonStyle(.borderless)
      .tint(.primary)
      .font(.title3)
      .frame(height: 50)
      .padding(.horizontal, 6)
      .glassEffect(.regular.interactive(), in: .capsule)
      .padding(.horizontal, 24)
      .padding(.bottom, 4)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("browser.bottomBar")
    }
  }
#endif

/// Shares the page's address (Messages, Mail, Copy, Add to Reading List...).
struct BrowserShareButton: View {
  let model: BrowserTabModel

  var body: some View {
    if let url = model.url, BrowserHistoryStore.isRecordable(url) {
      ShareLink(item: url, subject: Text(model.title), preview: SharePreview(model.displayTitle)) {
        Label("Share", systemImage: "square.and.arrow.up")
      }
      .accessibilityIdentifier("browser.share")
    } else {
      Button("Share", systemImage: "square.and.arrow.up") {}
        .disabled(true)
        .accessibilityIdentifier("browser.share")
    }
  }
}
