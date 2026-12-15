public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

extension NativeViewContext {
  /// A live remote browser tab (`OmnigentRemoteBrowser` on its fixture host) for the playground
  /// and gallery, which cannot depend on it; `nil` shows a static sample page.
  public var remoteBrowserPreview: (@MainActor () -> NativeView)? {
    get { self[RemoteBrowserPreviewOption.self] }
    set { self[RemoteBrowserPreviewOption.self] = newValue }
  }

  private enum RemoteBrowserPreviewOption: NativeContextKey {
    static let defaultValue: (@MainActor () -> NativeView)? = nil
  }
}
