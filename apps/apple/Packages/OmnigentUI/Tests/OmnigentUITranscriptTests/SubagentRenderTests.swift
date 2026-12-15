#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Sub-agent and phone posture rendering", .serialized)
  struct SubagentRenderTests {
    /// The composer count's list, with a child in each state it shows.
    private var list: SubagentRows {
      let children = AgentTreeActivity.allCases.filter(\.isTallied).map { status in
        SubagentChild(
          id: status.rawValue, title: "general-purpose:\(status.rawValue)",
          agent: "Check the \(status.title.lowercased()) path", status: status)
      }
      return SubagentRows(children: children, open: { _ in })
    }

    @Test("the count's list, the route back and the phone posture render at both widths")
    func render() throws {
      for width in [390.0, 760.0] {
        for scheme in [InterfaceScheme.light, .dark] {
          let layout: LayoutWidth = width < 600 ? .compact : .regular
          let suffix = "\(Int(width))-\(scheme == .dark ? "dark" : "light")"
          let rows = try RenderSupport.render(
            width: 360, height: 320, scheme: scheme, layout: layout
          ) { list.makeView(in: $0) }
          #expect(RenderSupport.inkCoverage(rows) > 0.01)
          try RenderSupport.write(rows, name: "rm-wave2a-subagents-\(suffix)")

          let parent = try RenderSupport.render(
            width: width, height: 844, scheme: scheme, layout: layout
          ) { SubagentPlayground().makeView(in: $0) }
          #expect(RenderSupport.inkCoverage(parent) > 0.01)
          try RenderSupport.write(parent, name: "rm-wave2a-parent-\(suffix)")

          let child = try RenderSupport.render(
            width: width, height: 520, scheme: scheme, layout: layout
          ) { context in
            TranscriptView(
              state: PreviewData.childConversation,
              actions: ConversationActions(openSession: { _ in })
            ).makeView(in: context)
          }
          try RenderSupport.write(child, name: "rm-wave2a-child-\(suffix)")

          let inbox = try RenderSupport.render(
            width: width, height: 844, scheme: scheme, layout: layout
          ) { InboxTriagePlayground().makeView(in: $0) }
          try RenderSupport.write(inbox, name: "rm-wave2a-inbox-\(suffix)")
        }
      }
      let phone = try RenderSupport.render(
        width: 440, height: 900, scheme: .light, layout: .compact
      ) { PhoneReadingPlayground().makeView(in: $0) }
      #expect(RenderSupport.inkCoverage(phone) > 0.01)
      try RenderSupport.write(phone, name: "rm-wave2a-phone-reading-light")
    }
  }
#endif
