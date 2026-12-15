public import Foundation
import Markdown
public import OmnigentPlatform

/// The links a chat can resolve from its own workspace and associated pull requests.
nonisolated public struct ChatPullRequestReferences: Hashable, Sendable {
  private var urls: [UInt64: URL] = [:]
  private var githubWorkspace: Bool

  /// Builds the scope from the workspace checkout host and hash-numbered PRs, in server order.
  public init(workspaceHost: String? = nil, links: [(UInt64, String)] = []) {
    githubWorkspace = workspaceHost == "github.com"
    var identities: [UInt64: String] = [:]
    var ambiguous: Set<UInt64> = []
    for (number, raw) in links {
      guard var parts = URLComponents(string: raw), let url = parts.url,
        ["http", "https"].contains(parts.scheme?.lowercased() ?? ""), parts.host != nil,
        parts.user == nil, parts.password == nil
      else { continue }
      parts.query = nil
      parts.fragment = nil
      let identity = (parts.string ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        .lowercased()
      if let known = identities[number] {
        if known != identity { ambiguous.insert(number) }
      } else {
        identities[number] = identity
        urls[number] = url
      }
    }
    for number in ambiguous { urls.removeValue(forKey: number) }
  }

  /// Markdown with recognized references linked and Plain rendering's links into the unchanged source.
  @MainActor func resolve(_ source: String) -> LinkedChatText? {
    guard githubWorkspace || !urls.isEmpty, source.contains("#") else { return nil }
    let candidates = ChatPullRequestScanner.references(in: source)
    var markdown = ""
    var previous = source.startIndex
    var spans: [SourceTinting.Span] = []
    for candidate in candidates {
      let url: URL?
      if let repo = candidate.repository {
        url =
          githubWorkspace ? URL(string: "https://github.com/\(repo)/pull/\(candidate.number)") : nil
      } else {
        url = urls[candidate.number]
      }
      guard let url else { continue }
      let utf8 = source.utf8
      let start = utf8.index(utf8.startIndex, offsetBy: candidate.range.lowerBound)
      let end = utf8.index(start, offsetBy: candidate.range.count)
      markdown +=
        source[previous..<start] + "[" + source[start..<end] + "](<" + url.absoluteString + ">)"
      spans.append(.init(range: candidate.range, tint: .link, link: url))
      previous = end
    }
    guard !spans.isEmpty else { return nil }
    markdown += source[previous...]
    return LinkedChatText(markdown: markdown, spans: spans)
  }
}

nonisolated struct LinkedChatText: Hashable, Sendable {
  let markdown: String
  let spans: [SourceTinting.Span]
}

/// Scan only source text nodes. Code, authored links, escapes, paths and URLs keep their meaning.
@MainActor
private enum ChatPullRequestScanner {
  struct Reference {
    let range: Range<Int>
    let number: UInt64
    let repository: String?
  }

  private static var cache = BoundedCache<String, [Reference]>(limit: 512)
  private static let nonOwners: Set<String> = [
    "origin", "upstream", "and", "or", "src", "lib", "doc", "docs", "test", "tests", "feature",
    "fix", "bugfix", "hotfix", "release", "chore",
  ]
  private static let unspaced =
    #"\p{script=Han}\p{script=Hiragana}\p{script=Katakana}\p{script=Hangul}"#
  private static let token = try? NSRegularExpression(
    pattern:
      "(^|[^\\p{L}\\p{N}\\p{M}_&/#.\\\\-]|[\(unspaced)])"
      + "((?:([A-Za-z0-9][A-Za-z0-9-]{0,38})/([A-Za-z0-9._-]{1,100}))?#([0-9]+))"
      + "(?!(?![\(unspaced)])[\\p{L}\\p{N}\\p{M}_]|\\.[\\p{L}\\p{N}])")
  private static let opaqueTag = #/<(/?)(a|code|pre|kbd|samp)(?=[\s/>])/#.ignoresCase()

  static func references(in source: String) -> [Reference] {
    cache.value(for: source) { scan(source) }
  }

  private static func scan(_ source: String) -> [Reference] {
    let lines = SourceTinting.lineStartOffsets(source[...])
    var references: [Reference] = []
    func visit(_ node: any Markup) {
      if node is Markdown.Link || node is Markdown.Image || node is InlineCode || node is CodeBlock
      {
        return
      }
      if node is Markdown.Text, let range = node.range,
        lines.indices.contains(range.lowerBound.line - 1),
        lines.indices.contains(range.upperBound.line - 1)
      {
        let start = lines[range.lowerBound.line - 1] + range.lowerBound.column - 1
        let end = lines[range.upperBound.line - 1] + range.upperBound.column - 1
        let bytes = source.utf8
        guard start >= 0, end > start, end <= bytes.count else { return }
        let lower = bytes.index(bytes.startIndex, offsetBy: start)
        let upper = bytes.index(lower, offsetBy: end - start)
        references += matches(String(source[lower..<upper]), base: start)
        return
      }
      var opaque: [String: Int] = [:]
      for child in node.children {
        if let html = child as? InlineHTML {
          for match in html.rawHTML.matches(of: opaqueTag) {
            let name = match.output.2.lowercased()
            opaque[name] = max(0, (opaque[name] ?? 0) + (match.output.1.isEmpty ? 1 : -1))
          }
        } else if !opaque.values.contains(where: { $0 > 0 }) {
          visit(child)
        }
      }
    }
    visit(Document(parsing: source, options: [.disableSmartOpts]))
    return references
  }

  private static func matches(_ text: String, base: Int) -> [Reference] {
    guard text.contains("#"), let token else { return [] }
    let addresses = MarkdownAutolink.addresses(in: text)
    let matches = token.matches(in: text, range: NSRange(text.startIndex..., in: text))
    return matches.compactMap { match in
      guard let range = Range(match.range(at: 2), in: text),
        let digits = Range(match.range(at: 5), in: text),
        text[digits].first != "0", text[digits].count <= 10, let number = UInt64(text[digits]),
        !addresses.contains(where: { $0.range.overlaps(range) })
      else { return nil }
      if let prefix = Range(match.range(at: 1), in: text), let character = text[prefix].first,
        character.isLetter, followsPath(text[..<prefix.upperBound])
      {
        return nil
      }
      var repository: String?
      if let ownerRange = Range(match.range(at: 3), in: text),
        let repoRange = Range(match.range(at: 4), in: text)
      {
        let owner = text[ownerRange]
        let repo = text[repoRange]
        guard owner.last != "-", !owner.allSatisfy(\.isNumber),
          !nonOwners.contains(owner.lowercased()),
          repo != ".", repo != "..", repo.firstMatch(of: /[^.]\.[A-Za-z0-9]+$/) == nil
        else { return nil }
        repository = "\(owner)/\(repo)"
      }
      let start = base + text.utf8.distance(from: text.utf8.startIndex, to: range.lowerBound)
      return Reference(
        range: start..<start + text[range].utf8.count, number: number, repository: repository)
    }
  }

  private static func followsPath(_ prefix: Substring) -> Bool {
    prefix.firstMatch(of: #/[/\\][\p{Han}\p{Hiragana}\p{Katakana}\p{Hangul}]+$/#) != nil
  }
}

extension NativeViewContext {
  /// The session scope for a side question's answer.
  public var chatPullRequestScope: ChatPullRequestReferences {
    get { self[ChatPullRequestScopeOption.self] }
    set { self[ChatPullRequestScopeOption.self] = newValue }
  }

  private enum ChatPullRequestScopeOption: NativeContextKey {
    static let defaultValue = ChatPullRequestReferences()
  }
}

struct SideAnswerMarkdown {
  let answer: String

  func makeView(in context: NativeViewContext) -> NativeView {
    MarkdownView(
      answer, isStreaming: false, linkedText: context.chatPullRequestScope.resolve(answer)
    )
    .makeView(in: context)
  }
}
