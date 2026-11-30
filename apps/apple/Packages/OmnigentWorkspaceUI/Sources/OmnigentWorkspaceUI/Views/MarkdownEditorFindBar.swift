import SwiftUI

#if os(macOS)
  import AppKit
#endif

/// Searches the live Markdown blocks without transferring keyboard focus to the editor.
struct MarkdownEditorFindBar: View {
  let request: Int
  let document: MarkdownEditingDocument
  let show: (MarkdownBlockSelection?) -> Void
  let close: () -> Void

  @State private var query = ""
  @State private var matches: [MarkdownBlockSelection] = []
  @State private var index = 0
  @FocusState private var focused: Bool

  var body: some View {
    HStack {
      TextField("Find in file", text: $query)
        .focused($focused)
        .autocorrectionDisabled()
        .onSubmit { step(1) }
        #if os(macOS)
          .onKeyPress(keys: [.return], phases: .down) { key in
            guard key.modifiers.isSubset(of: [.shift]),
              (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() != true
            else { return .ignored }
            step(key.modifiers.contains(.shift) ? -1 : 1)
            return .handled
          }
          .onExitCommand(perform: close)
        #endif
        .accessibilityIdentifier("workspace.markdown.find-field")
      if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        Text(matches.isEmpty ? "No results" : "\(index + 1) of \(matches.count)")
          .font(.caption).monospacedDigit().lineLimit(1)
          .accessibilityIdentifier("workspace.markdown.find-status")
      }
      stepButton("Previous Match", image: "chevron.up", offset: -1)
      stepButton("Next Match", image: "chevron.down", offset: 1)
      Button("Done", action: close)
    }
    .padding(.horizontal, 8)
    .onChange(of: request, initial: true) { focused = true }
    .onChange(of: query) {
      index = 0
      refresh()
    }
    .onChange(of: document.blocks.map(\.source)) { refresh() }
  }

  private func stepButton(_ title: String, image: String, offset: Int) -> some View {
    Button(title, systemImage: image) { step(offset) }
      .labelStyle(.iconOnly)
      .help(title)
      .keyboardShortcut("g", modifiers: offset > 0 ? .command : [.command, .shift])
      .disabled(matches.isEmpty)
  }

  private func refresh() {
    matches = document.matches(query)
    index = matches.isEmpty ? 0 : index % matches.count
    if focused { show(matches.isEmpty ? nil : matches[index]) }
  }

  private func step(_ offset: Int) {
    guard !matches.isEmpty else { return }
    index = (index + offset + matches.count) % matches.count
    show(matches[index])
  }

}
