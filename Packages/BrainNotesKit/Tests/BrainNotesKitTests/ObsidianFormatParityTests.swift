import BrainMerge
import Foundation
import Testing
@testable import BrainNotesKit

@Suite struct ObsidianFormatParityTests {
    @Test func inlineAndFrontmatterTagsAreNormalizedAndExpanded() {
        let text = """
        ---
        tags: [Project/Inkwell, ios, "#reading"]
        ---
        Body #nested/tag and #1 and example.com/page#fragment.
        `#code-tag` and
        ```
        # fenced
        ```
        """
        let tags = MarkdownTags.all(in: text)
        #expect(tags.contains("project"))
        #expect(tags.contains("project/inkwell"))
        #expect(tags.contains("ios"))
        #expect(tags.contains("reading"))
        #expect(tags.contains("nested"))
        #expect(tags.contains("nested/tag"))
        #expect(!tags.contains("1"))
        #expect(!tags.contains("fragment"))
        #expect(!tags.contains("code-tag"))
        #expect(!tags.contains("fenced"))
    }

    @Test func yamlIndentlessAndIndentedTagListsAreBothRead() {
        let text = """
        ---
        tags:
        - alpha
          - beta/gamma
        ---
        Body
        """
        let tags = MarkdownTags.all(in: text)
        #expect(tags.contains("alpha"))
        #expect(tags.contains("beta"))
        #expect(tags.contains("beta/gamma"))
        #expect(!tags.contains("-"))
    }

    @Test func tagSearchQuerySplitsFiltersFromText() {
        let parsed = MarkdownTags.parseSearchQuery("#project/inkwell release notes")
        #expect(parsed.tags == ["project", "project/inkwell"])
        #expect(parsed.text == "release notes")
        #expect(MarkdownTags.normalized("#2026") == nil)
        #expect(MarkdownTags.normalized("#a/b/c") == "a/b/c")
    }


    @Test func tagsAreIndexedAndFilterSearchAloneOrWithText() async throws {
        let index = try SearchIndex(path: nil)
        try index.upsert(path: "a.md", text: "---\ntags: [Project/Inkwell, ios]\n---\n# Alpha\nrelease notes\n", modified: nil)
        try index.upsert(path: "b.md", text: "# Beta\nrelease notes #project/inkwell\n", modified: nil)
        try index.upsert(path: "c.md", text: "# Gamma\nother #ios-notes\n", modified: nil)
        #expect(await index.search("#project/inkwell").map(\.path).sorted() == ["a.md", "b.md"])
        #expect(await index.search("#project release").map(\.path).sorted() == ["a.md", "b.md"])
        #expect(await index.search("#ios").map(\.path) == ["a.md"], "exact comma matching does not confuse ios-notes")
        #expect(await index.search("#missing").isEmpty)
    }

    @Test func hiddenNotesKeepTheirTagsOutOfDefaultSearch() async throws {
        let index = try SearchIndex(path: nil)
        try index.upsert(path: "hidden.md", text: "---\nhidden: true\ntags: [secret-tag]\n---\n# Hidden\n", modified: nil)
        try index.upsert(path: "visible.md", text: "# Visible #secret-tag\n", modified: nil)
        #expect(await index.search("#secret-tag").map(\.path) == ["visible.md"])
        index.includeHidden = true
        #expect(await index.search("#secret-tag").map(\.path).sorted() == ["hidden.md", "visible.md"])
    }

    @Test func inlineScannerFindsTagsMathAndFootnotesWithoutTreatingCurrencyAsMath() {
        let line = MarkdownInline.line("A #tag costs $5 and $10, but $x^2$ and $$y$$.[^n]\n[^n]: Footnote")
        var sawTag = false
        var inlineMath = 0
        var displayMath = false
        var sawFootnote = false
        for span in line.spans {
            switch span.kind {
            case let .tag(name): sawTag = sawTag || name == "tag"
            case let .math(display):
                inlineMath += 1
                displayMath = displayMath || display
            case .footnoteReference: sawFootnote = true
            default: break
            }
        }
        #expect(sawTag)
        #expect(inlineMath == 2, "only the two real math spans, not $5 and $10")
        #expect(displayMath)
        #expect(sawFootnote)

        let definition = MarkdownInline.line("[^n]: Footnote")
        #expect(definition.spans.contains { span in
            if case .footnoteDefinition = span.kind { return true }
            return false
        })
    }

    @Test func obsidianMathCurrencyEdgesAreNotMath() {
        func mathCount(_ text: String) -> Int {
            MarkdownInline.line(text).spans.filter { span in
                if case .math = span.kind { return true }
                return false
            }.count
        }
        #expect(mathCount("$ x$") == 0, "opening dollar followed by whitespace")
        #expect(mathCount("$x $") == 0, "closing dollar preceded by whitespace")
        #expect(mathCount("$x$5") == 0, "closing dollar followed by a digit")
        #expect(mathCount("$x$") == 1)
        #expect(mathCount("$$x$$") == 1)
    }

    @Test func obsidianCalloutsScanAliasesCustomTitlesAndFoldMarkers() {
        let text = """
        > [!WARNING]- Careful here
        > first body
        > second body

        > [!tldr]+
        > summary body
        """
        let ns = text as NSString
        let spans = CalloutSections.scan(ns, fences: FencedCode(text: ns))
        #expect(spans.count == 2)
        guard spans.count == 2 else { return }
        #expect(spans[0].kind == .warning)
        #expect(spans[0].customTitle == "Careful here")
        #expect(spans[0].startsCollapsed)
        #expect(spans[0].isFoldable)
        #expect(spans[1].kind == .abstract)
        #expect(spans[1].foldMarker == .expanded)
        #expect(ns.substring(with: spans[0].bodyRange).contains("first body"))
    }

    @Test func displayMathBlocksAreFencedCodeAware() {
        let text = """
        $$
        x^2
        $$
        ```
        $$
        not math
        $$
        ```
        """
        let ns = text as NSString
        let blocks = DisplayMathBlocks.scan(ns, fences: FencedCode(text: ns))
        #expect(blocks.count == 1)
        #expect(DisplayMathBlocks.role(at: 0, in: blocks) == .opening)
        #expect(ns.substring(with: blocks[0].contentRange).contains("x^2"))
    }

    @Test func noteEmbedsParseAliasesHeadingsAndRejectMedia() {
        let embed = NoteEmbedMarkdown.standaloneEmbed("![[Folder/Other Note#Deep Heading|Alias]]")
        #expect(embed?.target == "Folder/Other Note")
        #expect(embed?.anchor == "Deep Heading")
        #expect(embed?.alias == "Alias")
        #expect(NoteEmbedMarkdown.standaloneEmbed("![[image.png]]") == nil)
        #expect(NoteEmbedMarkdown.standaloneEmbed("![[diagram.svg]]") == nil)
        #expect(NoteEmbedMarkdown.standaloneEmbed("![[2026.01.Plan]]")?.target == "2026.01.Plan")
    }

    @Test func headingNavigationIsCaseAndPunctuationTolerant() {
        let text = "# Top\n\n## Deep, Heading!\nbody\n\n## Next\n"
        let range = HeadingNavigation.targetRange(for: "deep heading", in: text)
        #expect(range != nil)
        if let range {
            #expect((text as NSString).substring(with: range).contains("## Deep"))
        }
        #expect(HeadingNavigation.sectionText(for: "deep heading", in: text)?.contains("body") == true)
        #expect(HeadingNavigation.sectionText(for: "deep heading", in: text)?.contains("## Next") == false)
    }

    @Test func recursiveNoteEmbedsStopAtCycles() {
        let notes: [String: String] = [
            "a.md": "A\n![[B]]\n",
            "b.md": "B\n![[A]]\n",
        ]
        let embed = NoteEmbed(target: "A", anchor: nil, alias: nil)
        let expanded = NoteEmbedMarkdown.expandedContent(
            of: notes["a.md"] ?? "",
            embed: embed,
            rootPath: "a.md",
            read: { notes[$0.lowercased()] },
            resolve: { nested, _ in nested.target.lowercased() + ".md" },
            visited: ["a.md"]
        )
        #expect(expanded.contains("B"))
        #expect(expanded.contains("Recursive note embed skipped"))
    }

    @Test func svgIsAnAttachmentButNotANote() {
        #expect(AttachmentKind.kind(forPath: "assets/diagram.svg") == .svg)
        #expect(PathPolicy.isSyncable("assets/diagram.svg"))
        #expect(!PathPolicy.isVisible("assets/diagram.svg"))
    }
}
