import SwiftUI

/// An AskUserQuestion custom answer with the current server's session picker.
struct AnswerSessionField: View {
  @Binding var text: String
  @Binding var tags: [AnswerSessionTag]
  let directory: AnswerSessionDirectory
  @State private var selection: TextSelection?
  @State private var found: [AnswerSession] = []
  @State private var index = 0
  @State private var dismissed: String?
  @FocusState private var focused: Bool

  private var query: Range<String.Index>? {
    guard focused, dismissed != text else { return nil }
    let caret: String.Index
    if case .selection(let range) = selection?.indices {
      guard range.isEmpty, let valid = range.lowerBound.samePosition(in: text) else { return nil }
      caret = valid
    } else {
      caret = text.endIndex
    }
    return Self.mention(in: text, at: caret, titles: found.map(\.title))
  }

  static func mention(in text: String, at caret: String.Index, titles: [String]) -> Range<
    String.Index
  >? {
    guard let sign = text[..<caret].lastIndex(of: "@"),
      sign == text.startIndex || text[text.index(before: sign)].isWhitespace
    else { return nil }
    let query = text[text.index(after: sign)..<caret]
    guard !query.contains("/"), !query.contains(where: { $0.isWhitespace && $0 != " " }) else {
      return nil
    }
    if query.contains(" ") {
      guard query.first != " ", !query.contains("  "), query.utf16.count <= 80,
        titles.contains(where: { $0.localizedCaseInsensitiveContains(String(query)) })
      else { return nil }
    }
    return sign..<caret
  }

  private var needle: String? { query.map { String(text[$0].dropFirst()) } }

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.tiny) {
      TextField("Other answer", text: $text, selection: $selection, axis: .vertical)
        .focused($focused)
        .onKeyPress(keys: [.upArrow, .downArrow, .return, .escape], phases: .down) { key in
          guard let query, key.modifiers.isEmpty else { return .ignored }
          if key.key == .escape {
            dismissed = text
            return .handled
          }
          guard !found.isEmpty else { return .ignored }
          switch key.key {
          case .upArrow: index = max(0, index - 1)
          case .downArrow: index = min(found.count - 1, index + 1)
          default: pick(found[min(index, found.count - 1)], replacing: query)
          }
          return .handled
        }
      if let query, !found.isEmpty {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(found.enumerated()), id: \.element.id) { offset, row in
              Button {
                pick(row, replacing: query)
              } label: {
                Label(row.title, systemImage: "bubble.left")
                  .frame(maxWidth: .infinity, alignment: .leading)
                  .padding(Theme.Spacing.extraSmall).contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .background(offset == index ? Color.accentColor.opacity(0.12) : Color.clear)
            }
          }
        }
        .frame(maxHeight: 160)
        .accessibilityLabel("Sessions")
      }
    }
    .task(id: needle) {
      guard let needle else {
        found = []
        return
      }
      index = 0
      let local = directory.loaded()
      found = rows(local, matching: needle)
      guard !needle.isEmpty else { return }
      do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
      let remote = await directory.search(needle)
      guard !Task.isCancelled else { return }
      found = rows(local + remote, matching: needle)
    }
  }

  private func rows(_ sessions: [AnswerSession], matching needle: String) -> [AnswerSession] {
    var seen = Set<String>()
    return sessions.filter {
      $0.hasValidID && (needle.isEmpty || $0.title.localizedCaseInsensitiveContains(needle))
        && seen.insert($0.id).inserted
    }
  }

  private func pick(_ session: AnswerSession, replacing query: Range<String.Index>) {
    let tag = AnswerSessionTag(session: session, existing: tags)
    let insertion = "@" + tag.label + " "
    let offset = text.distance(from: text.startIndex, to: query.lowerBound) + insertion.count
    var updated = text
    updated.replaceSubrange(query, with: insertion)
    text = updated
    if !tags.contains(tag) { tags.append(tag) }
    dismissed = updated
    selection = TextSelection(insertionPoint: updated.index(updated.startIndex, offsetBy: offset))
    focused = true
  }
}
