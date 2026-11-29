import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Web page addresses explicitly supplied by the user, without credentials or callback parameters.
nonisolated struct BrowserTabImport {
  var pages: [URL] = []

  mutating func add(_ urls: [String]) {
    var seen = Set(pages)
    for value in urls {
      let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
      guard var components = URLComponents(string: text),
        ["http", "https"].contains(components.scheme?.lowercased()),
        components.user == nil, components.password == nil, components.host?.isEmpty == false
      else { continue }
      components.query = nil
      components.fragment = nil
      guard let url = components.url, seen.insert(url).inserted else { continue }
      pages.append(url)
    }
  }

  mutating func addBookmarks(_ data: Data) throws {
    let result = try BrowserBookmarkHTML.parse(data)
    func links(_ entries: [BrowserBookmark]) -> [String] {
      entries.flatMap { entry in
        if let url = entry.url { return [url.absoluteString] }
        return links(entry.children ?? [])
      }
    }
    add(links(result.toolbar + result.other))
  }

  @MainActor func open(
    _ selection: Set<URL>, in environment: BrowserEnvironment, beside opener: BrowserTabModel
  ) {
    for (index, url) in pages.filter(selection.contains).enumerated() {
      environment.openTab(
        url: url, profileID: opener.profileID, opener: opener,
        disposition: index == 0 ? .foregroundTab : .backgroundTab)
    }
  }
}

struct BrowserTabImportView: View {
  let environment: BrowserEnvironment
  let opener: BrowserTabModel
  @Environment(\.dismiss) private var dismiss
  @State private var draft = ""
  @State private var review = BrowserTabImport()
  @State private var chosen: Set<URL> = []
  @State private var choosingFile = false
  @State private var error: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Import Tabs").font(.headline)
      Text(
        "Paste page addresses on separate lines or choose a bookmarks HTML export. Query strings and fragments are removed. Sign in to sites in this browser profile."
      )
      .font(.callout).foregroundStyle(.secondary)
      TextEditor(text: $draft).frame(minHeight: 50, maxHeight: 90)
        .accessibilityLabel("Page addresses")
      HStack {
        Button("Review Addresses") {
          let count = review.pages.count
          review.add(draft.components(separatedBy: .newlines))
          error = review.pages.count == count ? "No new web page addresses were found." : nil
          draft = ""
        }.disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        Button("Choose HTML File…") { choosingFile = true }
      }
      if let error { Text(error).foregroundStyle(.secondary) }
      List(review.pages, id: \.self) { page in
        Toggle(
          page.absoluteString,
          isOn: Binding(
            get: { chosen.contains(page) },
            set: {
              if $0 { chosen.insert(page) } else { chosen.remove(page) }
            }))
      }
      HStack {
        if !review.pages.isEmpty {
          Button(chosen.count == review.pages.count ? "Deselect All" : "Select All") {
            chosen = chosen.count == review.pages.count ? [] : Set(review.pages)
          }
        }
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Open Selected Tabs") {
          review.open(chosen, in: environment, beside: opener)
          dismiss()
        }.disabled(chosen.isEmpty).keyboardShortcut(.defaultAction)
      }
    }
    .padding().browserSheetFrame(width: 510, height: 440)
    .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.html]) { selection in
      do {
        let file = try selection.get()
        let access = file.startAccessingSecurityScopedResource()
        defer { if access { file.stopAccessingSecurityScopedResource() } }
        try review.addBookmarks(Data(contentsOf: file))
        error = review.pages.isEmpty ? "No web page addresses were found." : nil
      } catch let issue as CocoaError where issue.code == .userCancelled {} catch let issue {
        error = issue.localizedDescription
      }
    }
  }
}
