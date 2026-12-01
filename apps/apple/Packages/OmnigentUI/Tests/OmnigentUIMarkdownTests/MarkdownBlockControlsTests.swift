import CoreGraphics
import Foundation
import Testing

@testable import OmnigentUIComponents

@Suite("Markdown table and code exports")
struct MarkdownBlockControlsTests {
  private let table = MarkdownTable(
    header: ["Name", "Note"],
    rows: [["a|b", "says \"hi\", twice"], ["tab\there", "two\nlines"], ["short"]],
    alignments: [.leading, .trailing])

  @MainActor
  @Test(
    "Table controls keep their reading order, touch targets and export menus in both directions")
  func tableControlLayout() {
    let bounds = CGRect(x: 7, y: 2, width: 192, height: Theme.Control.target)
    let controls = MarkdownTableControl.allCases
    let forward = controls.map { $0.frame(in: bounds, rightToLeft: false) }
    let backward = controls.map { $0.frame(in: bounds, rightToLeft: true) }
    #expect(
      controls.map(\.identifier) == [
        "markdown.table.copy", "markdown.table.download", "markdown.table.expand",
      ])
    #expect(
      controls.map(\.actions) == [MarkdownTableAction.copy, MarkdownTableAction.download, []])
    #expect(forward.first?.minX == bounds.minX && backward.first?.maxX == bounds.maxX)
    for (left, right) in zip(forward, backward) {
      #expect(left.width == Theme.Control.target && right.size == left.size)
      #expect(left.minX - bounds.minX == bounds.maxX - right.maxX)
    }
    #expect(
      zip(forward, forward.dropFirst()).allSatisfy { $1.minX - $0.maxX == Theme.Spacing.extraSmall }
    )
  }

  @Test("tables copy as Markdown with escaped pipes and their alignment")
  func markdown() {
    #expect(
      MarkdownTableText.markdown(table) == """
        | Name | Note |
        | --- | ---: |
        | a\\|b | says "hi", twice |
        | tab\there | two lines |
        | short |  |

        """)
  }

  @Test("CSV quotes cells with commas, quotes and line breaks; TSV flattens them")
  func delimited() {
    #expect(
      MarkdownTableText.csv(table) == """
        Name,Note
        a|b,"says ""hi"", twice"
        tab\there,"two
        lines"
        short,

        """)
    #expect(
      MarkdownTableText.tsv(table)
        == "Name\tNote\na|b\tsays \"hi\", twice\ntab here\ttwo lines\nshort\t\n")
  }

  @Test("code downloads take the language's extension")
  func extensions() {
    #expect(CodeFileExtension.for("Python") == "py")
    #expect(CodeFileExtension.for("c++") == "cpp")
    #expect(CodeFileExtension.for("elixir") == "elixir")
    #expect(CodeFileExtension.for(nil) == "txt")
    #expect(CodeFileExtension.for("some lang!") == "txt")
  }
}
