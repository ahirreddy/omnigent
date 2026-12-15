import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

@MainActor
@Suite("Expanded plan steps")
struct PlanChecklistTests {
  private let scroll = PlanChecklistScroll(frame: CGRect(x: 0, y: 0, width: 240, height: 150))
  private let style = PlanChecklistStyle(NativeViewContext())

  private func show(_ todos: [SectionReading.Todo]) {
    let checklist = PlanChecklist(
      todos: todos, maxHeight: 150, horizontalInset: 8, verticalInset: 4)
    scroll.update(checklist, style: style)
    #if os(macOS)
      scroll.layoutSubtreeIfNeeded()
    #else
      scroll.layoutIfNeeded()
    #endif
  }

  @Test("Steps wrap to the pane width and a long plan stays inside the card")
  func wrapAndScroll() throws {
    let text = Array(repeating: "Read the complete plan", count: 5).joined(separator: " ")
    let steps = (0..<24).map { SectionReading.Todo(id: String($0), state: .pending, text: text) }
    show([steps[0]])
    #expect(scroll.size(at: nil).width > 240)
    #expect(scroll.size(at: 240).height < scroll.size(at: 120).height)
    #expect(scroll.size(at: 240).height < 150)
    show(steps)
    #expect(scroll.size(at: 240).height == 150)
    let last = try #require(scroll.rows.last)
    #expect(last.frame.minY > 150)
    #if os(macOS)
      let document = try #require(scroll.documentView)
      #expect(last.frame.maxY + 4 == document.frame.height)
      scroll.contentView.scroll(to: CGPoint(x: 0, y: 120))
      scroll.reflectScrolledClipView(scroll.contentView)
      #expect(scroll.contentView.bounds.minY == 120)
    #else
      #expect(last.frame.maxY + 4 == scroll.contentSize.height)
      scroll.contentOffset.y = 120
      #expect(scroll.isScrollEnabled)
    #endif
    show([])
    #expect(scroll.size(at: 240).height == 8)
    #if os(macOS)
      #expect(scroll.contentView.bounds.minY == 0)
    #else
      #expect(scroll.contentOffset.y == 0)
      #expect(!scroll.isScrollEnabled)
    #endif
  }

  @Test("A reordered step keeps its accessibility element and announces its new state")
  func editAndReorder() throws {
    let first = SectionReading.Todo(id: "one", state: .pending, text: "First")
    let second = SectionReading.Todo(id: "two", state: .inProgress, text: "Second")
    show([first, second])
    let original = try #require(scroll.rows.last)
    show([.init(id: second.id, state: .completed, text: "Reviewed"), first])
    #expect(scroll.rows.first === original)
    #expect(scroll.rows[0].frame.maxY < scroll.rows[1].frame.minY)
    #if os(macOS)
      #expect(original.accessibilityLabel() == "Reviewed")
      #expect(original.accessibilityValue() as? String == "Done")
      #expect(scroll.rows[1].accessibilityValue() as? String == "Not started")
      #expect(
        scroll.documentView?.accessibilityChildren()?.first as? PlanChecklistStep === original)
    #else
      #expect(original.accessibilityLabel == "Reviewed")
      #expect(original.accessibilityValue == "Done")
      #expect(scroll.rows[1].accessibilityValue == "Not started")
      #expect(original.superview?.accessibilityElements?.first as? PlanChecklistStep === original)
    #endif
  }

  @Test(
    "Completed steps are struck through and active steps keep their emphasis in right-to-left layouts"
  )
  func stepAppearance() {
    var environment = NativeViewContext()
    environment.layoutDirection = .rightToLeft
    let style = PlanChecklistStyle(environment)
    let done = PlanStepAppearance(.completed, style: style)
    let active = PlanStepAppearance(.inProgress, style: style)
    #expect(done.attributes[.strikethroughStyle] as? Int == NSUnderlineStyle.single.rawValue)
    #expect(active.attributes[.strikethroughStyle] == nil)
    #expect(active.attributes[.font] as? PlatformFont == style.activeFont)
    #expect((active.attributes[.paragraphStyle] as? NSParagraphStyle)?.alignment == .right)
    #expect(done.symbol != nil && active.symbol != nil)
  }
}
