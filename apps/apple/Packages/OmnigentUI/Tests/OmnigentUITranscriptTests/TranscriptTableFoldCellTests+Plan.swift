#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents

  extension TranscriptTableFoldCellTests {
    @Test("The CLI header resizes around a shared plan and keeps the history action separate")
    func cliPlanHeader() throws {
      let environment = TranscriptTableEnvironment()
      environment.values = NativeViewContext()
      let style = TranscriptTableTextStyle(environment: environment)
      let cli = TranscriptTableCLIStyle(environment: environment, textStyle: style)
      let folds = TranscriptTableFolds()
      var reads = 0
      let cell = TranscriptTableHistoryCell(style: style, cli: cli, folds: folds) { reads += 1 }
      let plan = EventSection(
        id: "todos", title: "Plan", summary: "",
        details: (0..<24).map {
          DetailSection(id: String($0), title: "Pending", text: "Review step \($0)")
        })
      let row = TranscriptTableRow(.header(.init(isCLI: true, history: .offersOlder, plan: plan)))
      cell.show(row, version: 1, width: 400)
      let card = try #require(cell.subviews.compactMap { $0 as? MacPlanCardView }.first)
      let button = try #require(card.subviews.compactMap { $0 as? MacPressButton }.first)
      let collapsed = cell.idealHeight
      #expect(button.cell?.accessibilityPerformPress() == true)
      let list = try #require(card.subviews.compactMap { $0 as? PlanChecklistScroll }.first)
      #expect(folds.isExpanded(PlanCard.disclosureKey(plan), isLive: false))
      #expect(list.rows.count == 24 && cell.idealHeight >= collapsed + 150)
      #expect(reads == 0)
      let firstStep = try #require(list.rows.first)
      var updated = plan
      updated.details[0].title = "Completed"
      let revised = TranscriptTableRow(
        .header(.init(isCLI: true, history: .offersOlder, plan: updated)))
      cell.show(revised, version: 2, width: 185)
      #expect(button.accessibilityLabel() == "Plan (1/24)")
      #expect(list.rows.first === firstStep && firstStep.accessibilityValue() as? String == "Done")
      #expect(
        card.frame.width <= 185
          && list === card.subviews.compactMap { $0 as? PlanChecklistScroll }.first)
      cell.show(TranscriptTableRow(.header(.init())), version: 3, width: 185)
      #expect(unsafe card.superview == nil)
      cell.show(row, version: 4, width: 400)
      let restored = try #require(cell.subviews.compactMap { $0 as? MacPlanCardView }.first)
      #expect(restored.subviews.contains { $0 is PlanChecklistScroll })
    }
  }
#endif
