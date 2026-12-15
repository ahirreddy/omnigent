import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Design system: themes, color roles, surfaces, type, pills and glyphs.
enum DesignSystemCatalog {
  static var entries: [CatalogEntry] {
    [
      .component(
        .designSystem, "themes", "Theme Palettes",
        summary: "Every built-in palette and Custom, light and dark side by side.",
        systemImage: "paintpalette", canvas: .column(width: 1_000),
        keywords: ["palette", "colors"],
        states: [
          CatalogState("all", "All palettes") {
            SizedContent(ThemeGalleryView().makeView(in: $0.environment), height: 1100)
          }
        ]),
      .component(
        .designSystem, "color-roles", "Color Roles",
        summary: "The theme's semantic roles: one primary action, needs-you, links and status.",
        systemImage: "swatchpalette", canvas: .column(width: 720),
        keywords: ["accent", "brand", "status"],
        states: [
          CatalogState("roles", "Roles", note: "Pink is for needs-you and the primary action only.")
          {
            ColorRoleSheet().makeView(in: $0.environment)
          }
        ]),
      .component(
        .designSystem, "theme-settings", "Theme Settings",
        summary: "The Appearance settings pane, editing the gallery's own palette.",
        systemImage: "slider.horizontal.3", canvas: .fixed(width: 560, height: 720),
        keywords: ["appearance", "custom"],
        states: [
          CatalogState("pane", "Pane", note: "Changes here restyle the whole gallery.") { context in
            NativeScrollPane(
              content: ThemeSettingsView(preferences: context.preferences).makeView(
                in: context.environment))
          }
        ]),
      .component(
        .designSystem, "surfaces", "Card Surfaces",
        summary: "The opaque card with its semantic border and status washes.",
        systemImage: "rectangle.on.rectangle", canvas: .column(width: 640),
        keywords: ["card", "border"],
        states: [CatalogState("tints", "Tints") { SurfaceSheet().makeView(in: $0.environment) }]),
      .component(
        .designSystem, "type", "Type and Reading Column",
        summary: "Prose style and the transcript's readable column.",
        systemImage: "textformat.size", canvas: .column(width: 900),
        keywords: ["typography", "font"],
        states: [
          CatalogState("prose", "Prose") { TypeSheet().makeView(in: $0.environment) },
          CatalogState("long", "Long words", note: "Unbroken paths and URLs must wrap.") {
            TypeSheet(text: CatalogSamples.longText).makeView(in: $0.environment)
          },
        ]),
      .component(
        .designSystem, "buttons", "Buttons",
        summary: "The single primary action, secondary buttons and copy.",
        systemImage: "button.horizontal", canvas: .column(width: 560),
        keywords: ["primary", "copy"],
        states: [
          CatalogState("enabled", "Enabled") {
            ButtonSheet(isEnabled: true).makeView(in: $0.environment)
          },
          CatalogState("disabled", "Disabled") {
            ButtonSheet(isEnabled: false).makeView(in: $0.environment)
          },
        ]),
      .component(
        .designSystem, "pills", "Pills and Indicators",
        summary: "Status pills, the live dot and the typing indicator.",
        systemImage: "capsule", canvas: .column(width: 560), keywords: ["status", "badge", "live"],
        states: [CatalogState("all", "All") { PillSheet().makeView(in: $0.environment) }]),
      .component(
        .designSystem, "harness-glyphs", "Harness Glyphs",
        summary: "Each harness's glyph and label, plus an unknown harness.",
        systemImage: "seal", canvas: .column(width: 560), keywords: ["codex", "claude", "agent"],
        states: [CatalogState("all", "All") { HarnessSheet().makeView(in: $0.environment) }]),
      .component(
        .designSystem, "otto", "Otto",
        summary: "The mascot, idle, looking around and working.",
        systemImage: "face.smiling", canvas: .column(width: 420), keywords: ["mascot"],
        states: [
          CatalogState("idle", "Idle") { catalogStack([OttoView().makeView(in: $0.environment)]) },
          CatalogState("gaze", "Looking") {
            catalogStack([
              OttoView(gaze: CGSize(width: 0.6, height: -0.4)).makeView(in: $0.environment)
            ])
          },
          CatalogState("working", "Working") {
            catalogStack([OttoView(isWorking: true).makeView(in: $0.environment)])
          },
        ]),
    ]
  }
}

/// Long sample text and other strings shared by catalog states.
enum CatalogSamples {
  static let longText = """
    Updated apps/apple/Packages/OmnigentUI/Sources/OmnigentUIComponents/Gallery/Catalog/\
    CatalogDesignSystem.swift and https://omnigent.example.com/c/sess_7Hq2?message=resp_0123456789abcdef \
    so every unbroken path wraps instead of widening the column. Supercalifragilisticexpialidocious \
    identifiers like refreshTokenExpiryWindowSecondsUntilForcedReauthentication must wrap too.
    """
}

private struct ColorRoleSheet {
  private let roles: [(String, ThemeColor)] = [
    ("Accent: the primary action", Theme.accent),
    ("Brand accent: needs you", Theme.brandAccent),
    ("Link", Theme.link),
    ("Running", Theme.running),
    ("Success", Theme.success),
    ("Warning", Theme.warning),
    ("Failure", Theme.failure),
    ("Info and unread", Theme.info),
    ("Selection", Theme.selection),
    ("User bubble", Theme.userBubble),
    ("Diff added", ThemeColor.diffAdded),
    ("Diff removed", ThemeColor.diffRemoved),
  ]

  func makeView(in context: NativeViewContext) -> NativeView {
    let cards = roles.map { name, color -> NativeView in
      let colorBox = NativeView(frame: .zero)
      colorBox.catalogLayer.cornerRadius = Theme.Radius.small
      colorBox.catalogLayer.backgroundColor = color.resolve(in: context).cgColor
      colorBox.catalogLayer.borderWidth = 0.5
      colorBox.catalogLayer.borderColor = NativeColor.secondaryText.withAlphaComponent(0.55).cgColor
      let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
      row.append(SizedContent(colorBox, width: 36, height: 36))
      row.append(contentLabel(name, font: context.font(.callout)), share: 1)
      return SizedContent(row, width: 206)
    }
    return catalogStack([FlowLayout(spacing: Theme.Spacing.medium, views: cards)])
  }
}

private struct SurfaceSheet {
  func makeView(in context: NativeViewContext) -> NativeView {
    let tints: [(String, ThemeColor?)] = [
      ("Plain", nil), ("Needs you", Theme.brandAccent), ("Failure", Theme.failure),
      ("Warning", Theme.warning), ("Success", Theme.success),
    ]
    return catalogStack(
      tints.map { title, tint in
        let card = NativeStack(spacing: Theme.Spacing.extraSmall, insets: .init(Theme.Spacing.card))
        card.append(contentLabel(title, font: context.font(.body, weight: .medium)))
        card.append(
          contentLabel(
            "A card surface with \(title.lowercased()) emphasis.", font: context.font(.callout),
            color: .secondaryText))
        card.backdrop = ThemeBackdrop(.card(tint: tint, stroke: tint?.opacity(0.4)), in: context)
        return card
      })
  }
}

private struct TypeSheet {
  var text = PreviewData.assistantMarkdown

  func makeView(in context: NativeViewContext) -> NativeView {
    var environment = context
    environment.applyReadingStyle(context.transcriptAppearance, hasHinge: context.hasDeviceHinge)
    let ramp = environment.typeRamp
    func row(_ name: String, size: CGFloat, lineHeight: CGFloat, font: NativeFont) -> NativeView {
      let metrics = "\(size.formatted()) / \(lineHeight.formatted()) pt"
      return ContentPair(contentLabel(name, font: font), context.formDetail(metrics))
    }
    let table = NativeStack(spacing: Theme.Spacing.small)
    for level in 1...4 {
      table.append(
        row(
          "Heading \(level)", size: ramp.heading(level), lineHeight: ramp.headingLineHeight(level),
          font: .systemFont(ofSize: ramp.heading(level), weight: .semibold)))
    }
    table.append(
      row(
        "Body", size: ramp.body, lineHeight: ramp.bodyLineHeight,
        font: .systemFont(ofSize: ramp.body)))
    table.append(
      row(
        "Code", size: ramp.code, lineHeight: ramp.codeLineHeight,
        font: .monospacedSystemFont(ofSize: ramp.code, weight: .regular)))
    let markdown = MarkdownView(text).makeView(in: environment)
    return catalogStack([
      contentLabel("What should we work on?", font: context.font(.title1, weight: .semibold)),
      context.formDetail("Section label"), table,
      ContentColumn(markdown, maximum: Theme.transcriptWidth),
    ])
  }
}

private struct ButtonSheet {
  let isEnabled: Bool

  func makeView(in context: NativeViewContext) -> NativeView {
    let environment = context.setting(\.isEnabled, isEnabled)
    func button(
      _ title: String, primary: Bool = false, destructive: Bool = false, large: Bool = false
    ) -> ContentAction {
      let action = ContentAction(title, in: environment) {}
      #if os(macOS)
        action.isBordered = true
        action.bezelStyle = .push
        action.controlSize = large ? .large : .regular
        action.contentTintColor = nil
        if primary { action.bezelColor = context.controlAccent }
        action.hasDestructiveAction = destructive
      #else
        var appearance: UIButton.Configuration = primary ? .filled() : .bordered()
        appearance.title = title
        appearance.buttonSize = large ? .large : .medium
        action.configuration = appearance
        if destructive { action.tintColor = .systemRed }
      #endif
      return action
    }
    let actions = FlowLayout(
      spacing: Theme.Spacing.medium,
      views: [
        button("Send", primary: true), button("Share"), ContentAction("Cancel", in: environment) {},
        button("Delete", destructive: true),
      ])
    let decisions = FlowLayout(
      spacing: Theme.Spacing.medium,
      views: [
        button("Approve", primary: true, large: true), button("Reject", large: true),
        CopyButton(text: "cargo test -p omnigent-core").makeView(in: environment),
      ])
    return catalogStack([actions, decisions])
  }
}

private struct PillSheet {
  func makeView(in context: NativeViewContext) -> NativeView {
    func pill(_ title: String, _ image: String? = nil, _ tint: ThemeColor = .secondary)
      -> NativeView
    {
      let row = NativeStack(.horizontal, spacing: 5, insets: .init(horizontal: 8, vertical: 4))
      let color = tint.resolve(in: context)
      if let image { row.append(contentIcon(image, size: 13, color: color)) }
      row.append(
        contentLabel(title, font: context.font(.caption1, weight: .medium), color: color, lines: 1))
      row.backdrop = ThemeBackdrop(.card(tint: tint.opacity(0.13)), in: context, radius: 14)
      return row
    }
    let pills = FlowLayout(views: [
      pill("Needs you", "hand.raised", Theme.brandAccent),
      pill("Running", "circle.dotted", Theme.running),
      pill("Failed", "exclamationmark.triangle", Theme.failure),
      pill("Done", "checkmark", Theme.success),
      pill("Read only", "eye"), pill("A long pill label that should truncate or wrap gracefully"),
    ])
    let indicators = NativeStack(.horizontal, spacing: Theme.Spacing.large)
    for color in [Theme.running, Theme.brandAccent] {
      let dot = LoopingIndicator(
        shape: LiveIndicator.shape, motion: LiveIndicator.motion, color: color)
      indicators.append(
        SizedContent(
          dot.makeView(in: context), width: LiveIndicator.size.width,
          height: LiveIndicator.size.height))
    }
    let dots = LoopingIndicator(shape: TypingIndicator.shape, motion: TypingIndicator.motion)
    indicators.append(
      SizedContent(
        dots.makeView(in: context), width: TypingIndicator.size.width,
        height: TypingIndicator.size.height))
    return catalogStack([
      catalogSample("Pills", view: pills, in: context),
      catalogSample("Live and typing", view: indicators, in: context),
    ])
  }
}

private struct HarnessSheet {
  private let harnesses = [
    "codex", "claude", "claude-sdk", "cursor", "antigravity", "gemini", "pi", "openai-agents",
    "something-new",
  ]

  func makeView(in context: NativeViewContext) -> NativeView {
    let rows = harnesses.map { harness -> NativeView in
      let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
      row.append(HarnessGlyph(harness: harness, size: 24).makeView(in: context))
      row.append(
        contentLabel(HarnessAppearance(harness: harness).label, font: context.font(.body)), share: 1
      )
      row.append(
        contentLabel(
          harness, font: .monospacedSystemFont(ofSize: 12, weight: .regular), color: .secondaryText)
      )
      return row
    }
    return catalogStack(rows, spacing: Theme.Spacing.medium)
  }
}
