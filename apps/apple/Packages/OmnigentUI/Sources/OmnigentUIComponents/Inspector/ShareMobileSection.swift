import OmnigentAuthUI
import SwiftUI

/// Shows a session link without changing access. File links require confirmed workspace sharing.
struct ShareMobileSection: View {
  let session: URL
  let state: ShareViewState
  let actions: ShareActions

  private struct Code: Identifiable, Equatable {
    let id: URL
    var path: String?
  }

  @State private var shown: Code?
  @State private var requestedFile: Code?
  @State private var fileFailed = false

  private var currentFile: Code? {
    actions.mobileFile?().map { Code(id: $0.link, path: $0.path) }
  }

  var body: some View {
    Section {
      Button("Open in mobile app", systemImage: "qrcode") {
        requestedFile = nil
        fileFailed = false
        shown = Code(id: session)
      }
      .accessibilityIdentifier("share-mobile")
      if let file = currentFile {
        Button("Open file in mobile app", systemImage: "qrcode.viewfinder") {
          requestedFile = file
          fileFailed = false
        }
        .disabled(actions.prepareMobileFile == nil || requestedFile != nil || state.isSaving)
        .accessibilityIdentifier("share-mobile-file")
        Text(file.path ?? "").font(.caption).foregroundStyle(.secondary)
        if !state.workspaceFiles, actions.prepareMobileFile != nil {
          Text("Opening this file link turns on workspace browsing for people with session access.")
            .font(.caption).foregroundStyle(.secondary)
        }
        if fileFailed, state.errorMessage == nil {
          Text("Workspace file access could not be confirmed. Try opening the file link again.")
            .foregroundStyle(Theme.failure)
        }
      }
    }
    .task(id: requestedFile) {
      guard let file = requestedFile else { return }
      let ready = await actions.prepareMobileFile?() == true
      guard !Task.isCancelled, requestedFile == file else { return }
      guard currentFile == file else {
        requestedFile = nil
        return
      }
      requestedFile = nil
      if ready { shown = file } else { fileFailed = true }
    }
    .onChange(of: currentFile) { _, _ in
      requestedFile = nil
      fileFailed = false
      if shown?.path != nil { shown = nil }
    }
    .onChange(of: state.workspaceFiles) { _, enabled in
      if !enabled, shown?.path != nil { shown = nil }
    }
    .sheet(item: $shown) { code in
      VStack(spacing: Theme.Spacing.medium) {
        Text("Open in mobile app").font(.headline)
        Text(
          "Scan with your phone’s camera to open this \(code.path == nil ? "session" : "file") in Omnigent."
        )
        .multilineTextAlignment(.center)
        QRCodeTile(
          text: code.id.absoluteString, label: "QR code to open \(code.path ?? "this session")"
        )
        .frame(width: 224, height: 224)
        Text("Existing session permissions apply.").font(.caption).foregroundStyle(.secondary)
        Button("Close") { shown = nil }
          .keyboardShortcut(.cancelAction)
          .accessibilityIdentifier("share-mobile-close")
      }
      .padding()
      #if os(macOS)
        .frame(width: 360)
      #endif
    }
  }
}
