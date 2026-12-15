import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A command as the Codex CLI shows it: colored as shell, its first line beside "Ran".
enum CLIShell {
  nonisolated static func lines(_ script: String) -> [String] {
    script.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
  }

  static func highlighted(_ text: String, _ palette: CLIPalette) -> AttributedString {
    CodeHighlighting.attributed(text, spans: CodeHighlighting.spans(text, language: "bash")) {
      CLICodeHighlightCache.color($0, palette).color
    }
  }
}

/// "(+3 -1)": added lines green, removed lines red.
nonisolated enum CLIDiffCounts {
  static func append(
    to line: inout CLILineText, added: Int, removed: Int, _ palette: CLIPalette
  ) {
    line.append(" (")
    line.append("+\(added)", palette.added)
    line.append(" ")
    line.append("-\(removed)", palette.failure)
    line.append(")")
  }
}

enum CLIDiffFiles {
  static let previewRows = 12
  static let maxRows = 400

  nonisolated static func rows(of files: [CLIDiffFile], limit: Int) -> [[CLIDiffFile.Row]] {
    var budget = limit
    return files.map { file in
      let rows = Array(file.rows.prefix(budget))
      budget -= rows.count
      return rows
    }
  }
}

struct CLIExploredCell {
  let steps: [CLIToolStep]

  func makeView(in context: NativeViewContext) -> NativeView {
    let running = steps.contains { $0.entry.isRunning }
    var header = CLILineText()
    header.append(running ? "Exploring" : "Explored", bold: true)
    let stack = NativeStack(.vertical, spacing: CLIFontSize(context).lineSpacing)
    stack.append(
      CLIBulletLine(
        line: header, marker: running ? context.cliPalette.marker : nil, isLive: running
      ).makeView(in: context))
    for (index, line) in CLIExploredLine.lines(for: steps).enumerated() {
      stack.append(exploredRow(line, isFirst: index == 0, in: context))
    }
    return stack
  }

  private func exploredRow(_ line: CLIExploredLine, isFirst: Bool, in context: NativeViewContext)
    -> NativeView
  {
    let disclosure = RowDisclosure(context)
    let expanded = disclosure.binding("cli-explored-\(line.id)")
    return ObservedContent {
      let trees: [CLIWorkTree] =
        expanded.value
        ? line.steps.map { step in
          let key = "cli-explored-output-\(line.id)-\(step.id)"
          return CLIWorkTree(
            text: step.output ?? "(no output)", color: context.cliPalette.dim,
            limit: 40, showsAll: disclosure.isExpanded(key), action: key, indent: 2)
        } : []
      let detail = CLIWorkDetail.branch(
        line.text(context.cliPalette), isFirst: isFirst, id: line.id, trees: trees)
      let content = NativeCLIText(.detail(detail), in: context)
      content.onMore = { disclosure.choose(true, for: $0) }
      let actions = CLIToolStep.actions(for: line.steps, isExpanded: expanded.value) {
        expanded.value.toggle()
      }
      return content.cliActions(actions, in: context)
    }.named("tool-\(line.id)")
  }
}

extension CLIExploredLine {
  /// "Read a.swift, b.swift", "Search query in path" or "List path"; a failure says so.
  nonisolated func text(_ palette: CLIPalette) -> CLILineText {
    var text = CLILineText()
    text.append(title, palette.marker)
    for (index, target) in targets.enumerated() {
      text.append(index == 0 ? " " : ", ", palette.dim)
      text.append(target)
    }
    if let scope {
      text.append(" in ", palette.dim)
      text.append(scope)
    }
    if steps.contains(where: \.entry.isFailure) { text.append(" (failed)", palette.failure) }
    return text
  }
}
