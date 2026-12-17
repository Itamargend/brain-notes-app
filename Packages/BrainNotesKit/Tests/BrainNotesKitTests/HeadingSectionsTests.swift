import BrainNotesKit
import Foundation
import Testing

struct HeadingSectionsTests {
    @Test func topTitleIsNotFoldableWhileSectionsAndNestedSubheadingsAre() {
        let md = """
        # Document Title

        Intro line.

        ## First Section
        Body A
        ### Sub A1
        Sub body
        ## Second Section
        Body B
        """
        let sections = HeadingSections.scan(md)
        #expect(sections.count == 4)

        // # Document Title
        #expect(sections[0].level == 1)
        #expect(sections[0].isTopTitle == true)
        #expect(sections[0].isFoldable == false)

        // ## First Section owns Body A + ### Sub A1 + Sub body up to ## Second Section
        let ns = md as NSString
        let secondStart = ns.range(of: "## Second Section").location
        #expect(sections[1].level == 2)
        #expect(sections[1].isTopTitle == false)
        #expect(sections[1].isFoldable == true)
        #expect(NSMaxRange(sections[1].bodyRange) == secondStart)

        // ### Sub A1 owns Sub body up to ## Second Section
        #expect(sections[2].level == 3)
        #expect(sections[2].isFoldable == true)
        #expect(ns.substring(with: sections[2].bodyRange) == "Sub body\n")

        // ## Second Section owns Body B to EOF
        #expect(sections[3].level == 2)
        #expect(sections[3].isFoldable == true)
        #expect(ns.substring(with: sections[3].bodyRange) == "Body B")
    }

    @Test func secondLevelOneHeadingIsFoldable() {
        let md = "# Title\nIntro\n# Chapter 2\nDetails here"
        let sections = HeadingSections.scan(md)
        #expect(sections.count == 2)
        #expect(sections[0].isTopTitle == true)
        #expect(sections[0].isFoldable == false)
        #expect(sections[1].isTopTitle == false)
        #expect(sections[1].isFoldable == true)
    }

    @Test func headingStartingDocumentAtLevelTwoIsFoldable() {
        let md = "## Overview\nHello world"
        let sections = HeadingSections.scan(md)
        #expect(sections.count == 1)
        #expect(sections[0].isTopTitle == false)
        #expect(sections[0].isFoldable == true)
    }

    @Test func emptyHeadingWithoutBodyIsNotFoldable() {
        let md = "## Empty\n\n## Filled\nText"
        let sections = HeadingSections.scan(md)
        #expect(sections.count == 2)
        #expect(sections[0].isFoldable == false)
        #expect(sections[1].isFoldable == true)
    }

    @Test func hashesInsideFencedCodeAreIgnored() {
        let md = """
        ## Code Example
        ```python
        # Not a heading
        ## Also not a heading
        print("hi")
        ```
        After fence
        """
        let sections = HeadingSections.scan(md)
        #expect(sections.count == 1)
        #expect(sections[0].level == 2)
        #expect(sections[0].isFoldable == true)
        #expect(NSMaxRange(sections[0].bodyRange) == (md as NSString).length)
    }

    @Test func hebrewHeadingsAndUtf16OffsetsWorkCleanly() {
        let md = "# כותרת ראשית\n\n## סיכום יומי 🧠\nשורה ראשונה\nשורה שנייה\n## משימות\n- [ ] בדיקה"
        let ns = md as NSString
        let sections = HeadingSections.scan(ns, fences: FencedCode(text: ns))
        #expect(sections.count == 3)
        #expect(sections[0].isTopTitle == true)
        #expect(sections[1].isFoldable == true)
        #expect(sections[2].isFoldable == true)

        let collapsed: Set<Int> = [sections[1].headingRange.location]
        let folded = HeadingSections.foldedRanges(collapsedStarts: collapsed, in: sections)
        #expect(folded.count == 1)
        let firstBodyLoc = ns.range(of: "שורה ראשונה").location
        let nextHeadingLoc = sections[2].headingRange.location
        #expect(HeadingSections.isFolded(location: firstBodyLoc, in: folded) == true)
        #expect(HeadingSections.isFolded(location: sections[1].headingRange.location, in: folded) == false)
        #expect(HeadingSections.isFolded(location: nextHeadingLoc, in: folded) == false)

        // Caret on heading text does not trigger auto-unfold; caret inside body does; caret at start of next heading does not.
        #expect(HeadingSections.collapsedHeadingsContaining(selection: NSRange(location: sections[1].headingRange.location + 3, length: 0), collapsedStarts: collapsed, in: sections).isEmpty)
        #expect(HeadingSections.collapsedHeadingsContaining(selection: NSRange(location: firstBodyLoc, length: 0), collapsedStarts: collapsed, in: sections) == [sections[1].headingRange.location])
        #expect(HeadingSections.collapsedHeadingsContaining(selection: NSRange(location: nextHeadingLoc, length: 0), collapsedStarts: collapsed, in: sections).isEmpty)
    }

    @Test func remapShiftsHeadingsAfterEditsAndUnfoldsWhenBodyEdited() {
        let md = "## First\nAlpha\n## Second\nBeta"
        let sections = HeadingSections.scan(md)
        let secondStart = sections[1].headingRange.location
        let collapsed: Set<Int> = [secondStart]

        // Inserting 5 characters at the start of the document shifts Second by +5.
        let shifted = HeadingSections.remapCollapsedStarts(
            collapsed,
            oldSections: sections,
            edited: NSRange(location: 0, length: 5),
            delta: 5
        )
        #expect(shifted == [secondStart + 5])

        // Editing inside Second's folded body unfolds Second.
        let unfolded = HeadingSections.remapCollapsedStarts(
            collapsed,
            oldSections: sections,
            edited: NSRange(location: sections[1].bodyRange.location, length: 2),
            delta: 2
        )
        #expect(unfolded.isEmpty)
    }

    @Test func listPreferencesSpotlightDefaultsFalseAndRoundTrips() throws {
        let legacyJSON = Data("{\"sortBy\":\"title\",\"hideWhenInactive\":true}".utf8)
        let decoded = try JSONDecoder().decode(ListPreferences.self, from: legacyJSON)
        #expect(decoded.spotlightIndexingEnabled == false)
        #expect(decoded.hideWhenInactive == true)

        var updated = decoded
        updated.spotlightIndexingEnabled = true
        let encoded = try JSONEncoder().encode(updated)
        let roundTripped = try JSONDecoder().decode(ListPreferences.self, from: encoded)
        #expect(roundTripped.spotlightIndexingEnabled == true)
    }
}
