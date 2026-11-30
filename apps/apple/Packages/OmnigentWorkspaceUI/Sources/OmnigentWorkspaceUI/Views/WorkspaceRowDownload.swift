import SwiftUI

/// A file row's secondary action. Its button sits outside the gesture that opens the document.
struct WorkspaceRowDownload: ViewModifier {
  let path: String?
  let download: ((String) -> Void)?

  func body(content: Content) -> some View {
    #if os(macOS)
      if let path, let download {
        HStack(spacing: 2) {
          content
          Button {
            download(path)
          } label: {
            Image(systemName: "arrow.down.circle")
              .frame(width: 20, height: 20)
          }
          .buttonStyle(.borderless)
          .help("Download " + WorkspacePaths.name(of: path))
          .accessibilityLabel("Download " + WorkspacePaths.name(of: path))
          .accessibilityIdentifier("workspace.row.download." + path)
        }
      } else {
        content
      }
    #else
      content
    #endif
  }
}
