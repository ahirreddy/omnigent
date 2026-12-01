import SwiftUI

#if os(macOS)
  import AppKit
#elseif os(iOS)
  import UIKit
#endif

/// The editor, placeholder and wrapping measurement use the same type and line metrics.
struct ComposerDraftStyle: Equatable {
  static let horizontalPadding: CGFloat = 5

  struct CLIColors: Equatable {
    let text: SRGB
    let placeholder: SRGB
  }

  let fontSize: CGFloat
  let leading: CGFloat
  let lineHeight: CGFloat
  var cli: CLIColors?

  var font: Font {
    .system(size: fontSize, design: cli == nil ? .default : .monospaced)
  }

  #if os(macOS) || os(iOS)
    var nativeFont: PlatformFont {
      cli == nil
        ? PlatformFont.systemFont(ofSize: fontSize)
        : PlatformFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
    }
  #endif
}
