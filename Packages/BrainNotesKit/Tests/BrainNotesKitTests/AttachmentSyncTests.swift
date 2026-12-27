import Foundation
import Testing
@testable import BrainNotesKit

private func samplePNG(_ byte: UInt8 = 0x89) -> Data {
    Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, byte, 0x00, 0xFF, 0x10])
}

private func samplePDF(_ marker: UInt8 = 0x25) -> Data {
    Data([0x25, 0x50, 0x44, 0x46, 0x2D, 0x31, 0x2E, 0x34, 0x0A, marker, 0x00, 0xFF])
}

@Suite struct AttachmentMarkdownTests {
    @Test func standaloneEmbedsParseObsidianAndMarkdownForms() {
        let wiki = AttachmentMarkdown.standaloneEmbed("![[Bilder/screenshot 1.png|300]]")
        #expect(wiki?.target == "Bilder/screenshot 1.png")
        #expect(wiki?.width == 300)
        #expect(wiki?.kind == .image)

        let markdown = AttachmentMarkdown.standaloneEmbed("![Alt text](Bilder/dokument%20final.pdf)")
        #expect(markdown?.target == "Bilder/dokument final.pdf")
        #expect(markdown?.kind == .pdf)

        #expect(AttachmentMarkdown.standaloneEmbed("  ![[scan.pdf]]  ") != nil, "indentation is still a standalone embed")
        #expect(AttachmentMarkdown.standaloneEmbed("before ![[image.png]]") == nil)
        #expect(AttachmentMarkdown.standaloneEmbed("![[image.png]] after") == nil)
        #expect(AttachmentMarkdown.standaloneEmbed("[[not-an-embed.png]]") == nil)
        #expect(AttachmentMarkdown.standaloneEmbed("![[note.md]]") == nil)
        #expect(AttachmentMarkdown.standaloneEmbed("![](https://example.com/a.png)") == nil)
        #expect(AttachmentMarkdown.standaloneEmbed("![](data:image/png;base64,AAAA)") == nil)
    }

    @Test func wikiEmbedWidthsRoundTrip() {
        let target = "attachments/a chart.png"
        let syntax = AttachmentMarkdown.embedSyntax(target: target, width: 240)
        let embed = AttachmentMarkdown.standaloneEmbed(syntax)
        #expect(embed?.target == target)
        #expect(embed?.width == 240)

        let sized = AttachmentMarkdown.standaloneEmbed("![[attachments/a chart.png|240x160]]")
        #expect(sized?.width == 240, "Obsidian writes widthxheight; the width drives proportional scaling here")
    }

    @Test func markdownImagesUseObsidianWidthInAltText() {
        let widthOnly = AttachmentMarkdown.standaloneEmbed("![240](attachments/chart.png)")
        #expect(widthOnly?.target == "attachments/chart.png")
        #expect(widthOnly?.width == 240)
        let widthAndHeight = AttachmentMarkdown.standaloneEmbed("![chart|240x160](attachments/chart.png)")
        #expect(widthAndHeight?.width == 240)
        #expect(widthAndHeight?.alt == "chart")
    }

    @Test func attachmentTargetsResolveLikeObsidianLinks() {
        let paths = ["notes/alpha.md", "attachments/chart.png", "docs/manual.pdf"]
        #expect(AttachmentMarkdown.resolveAttachment("chart.png", from: "notes/alpha.md", paths: paths) == "attachments/chart.png")
        #expect(AttachmentMarkdown.resolveAttachment("../attachments/chart.png", from: "notes/alpha.md", paths: paths) == "attachments/chart.png")
        #expect(AttachmentMarkdown.resolveAttachment("docs/manual.pdf", from: "notes/alpha.md", paths: paths) == "docs/manual.pdf")
        #expect(AttachmentMarkdown.resolveAttachment("alpha.md", from: "notes/beta.md", paths: paths) == nil, "notes are not attachments")
        #expect(AttachmentMarkdown.resolveAttachment("missing.png", from: "notes/alpha.md", paths: paths) == nil)
    }

    @Test func attachmentLinksResolveAsFilesNotNotes() {
        let resolver = LinkResolver(paths: ["notes/alpha.md", "attachments/scan.png", "docs/manual.pdf"])
        #expect(resolver.resolve("attachments/scan.png", from: "notes/alpha.md") == "attachments/scan.png")
        #expect(resolver.resolve("scan.png", from: "notes/alpha.md") == "attachments/scan.png")
        #expect(resolver.resolveMarkdownLink("attachments/scan.png", from: "notes/alpha.md") == "attachments/scan.png")
        #expect(resolver.resolveMarkdownLink("docs/manual.pdf#page=2", from: "notes/alpha.md") == "docs/manual.pdf")
        #expect(resolver.resolveMarkdownLink("../docs/manual.pdf", from: "notes/alpha.md") == nil, "plain note links keep the existing no-traversal rule")
    }

    @Test func insertionMakesTheEmbedItsOwnBlock() {
        let edit = MarkdownEdits.insertAttachmentEmbed("attachments/chart.png", in: "one\ntwo", selection: NSRange(location: 3, length: 0))
        let out = ("one\ntwo" as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
        #expect(out == "one\n\n![[attachments/chart.png]]\n\ntwo")
        let caret = edit.selection.location
        #expect((out as NSString).substring(with: NSRange(location: max(0, caret - 1), length: 1)) == "\n")

        let atStart = MarkdownEdits.insertAttachmentEmbed("attachments/chart.png", in: "one", selection: NSRange(location: 0, length: 0))
        #expect(("one" as NSString).replacingCharacters(in: atStart.range, with: atStart.replacement) == "![[attachments/chart.png]]\n\none")

        let replacing = MarkdownEdits.insertAttachmentEmbed("attachments/chart.png", in: "keep this", selection: NSRange(location: 5, length: 4))
        #expect(("keep this" as NSString).replacingCharacters(in: replacing.range, with: replacing.replacement) == "keep \n\n![[attachments/chart.png]]\n")

        let atEnd = MarkdownEdits.insertAttachmentEmbed("attachments/chart.png", in: "one", selection: NSRange(location: 3, length: 0))
        #expect(("one" as NSString).replacingCharacters(in: atEnd.range, with: atEnd.replacement) == "one\n\n![[attachments/chart.png]]\n")
        #expect(atEnd.selection.location == ("one\n\n![[attachments/chart.png]]\n" as NSString).length)

        let crlf = MarkdownEdits.insertAttachmentEmbed("attachments/chart.png", in: "one\r\n", selection: NSRange(location: 5, length: 0))
        #expect(("one\r\n" as NSString).replacingCharacters(in: crlf.range, with: crlf.replacement) == "one\r\n\r\n![[attachments/chart.png]]\r\n", "CRLF is one line ending, so the embed still gets its blank line")
    }
}

@Suite(.serialized) struct AttachmentSyncTests {
    @Test func firstSyncDownloadsImagesAndPDFsByteForByte() async throws {
        let png = samplePNG()
        let pdf = samplePDF()
        let note = Data("# Images\n\n![[assets/photo.png]]\n".utf8)
        let h = try Harness(binaryFiles: [
            ("notes/alpha.md", note),
            ("assets/photo.png", png),
            ("docs/manual.pdf", pdf),
            ("assets/blob.bin", Data([0, 1, 2])),
        ])
        #expect(await h.sync() == .idle)
        #expect(h.localData("assets/photo.png") == png)
        #expect(h.localData("docs/manual.pdf") == pdf)
        #expect(h.localData("assets/blob.bin") == nil, "only supported attachment types sync")
        #expect(h.store.index.count() == 1, "attachments are files, not notes/search documents")
        #expect(h.store.journal.file("assets/photo.png")?.dirty == false)
        #expect(h.store.journal.file("docs/manual.pdf")?.dirty == false)
        #expect(h.store.files.exists("attachments/manifest.json") == false)
    }

    @Test func importingAnImageCopiesBytesIntoTheVaultAndPushesThem() async throws {
        let h = try Harness(binaryFiles: [])
        let png = samplePNG(0x42)
        let outcome = try h.store.importAttachment(data: png, suggestedName: "My Photo.PNG")
        guard case let .imported(path) = outcome else {
            Issue.record("image import was skipped: \(outcome)")
            return
        }
        #expect(path == "attachments/My Photo.png")
        #expect(h.localData(path) == png)
        #expect(h.store.journal.file(path)?.dirty == true)

        #expect(await h.sync() == .idle)
        #expect(await h.fake.data(path) == png)
        #expect(h.store.journal.file(path)?.dirty == false)
        #expect(h.store.journal.outbox().count == 0)
    }

    @Test func importingTheSameNameAgainChoosesAnObsidianStyleSibling() throws {
        let h = try Harness(binaryFiles: [])
        let first = try h.store.importAttachment(data: samplePNG(1), suggestedName: "scan.png")
        let second = try h.store.importAttachment(data: samplePNG(2), suggestedName: "scan.png")
        guard case let .imported(firstPath) = first, case let .imported(secondPath) = second else {
            Issue.record("repeated image import was skipped")
            return
        }
        #expect(firstPath == "attachments/scan.png")
        #expect(secondPath == "attachments/scan-2.png")
        #expect(h.localData(firstPath) == samplePNG(1))
        #expect(h.localData(secondPath) == samplePNG(2))
    }

    @Test func attachmentsSyncFromOneDeviceToAnother() async throws {
        let one = try Harness(binaryFiles: [])
        let pdf = samplePDF(0x77)
        let outcome = try one.store.importAttachment(data: pdf, suggestedName: "paper.pdf")
        guard case let .imported(path) = outcome else {
            Issue.record("PDF import was skipped: \(outcome)")
            return
        }
        #expect(await one.sync() == .idle)

        let two = try one.secondDevice()
        #expect(await two.sync() == .idle)
        #expect(two.localData(path) == pdf)
        #expect(two.store.journal.file(path)?.dirty == false)
    }

    @Test func aRemoteAttachmentEditIsPulledByteForByte() async throws {
        let before = samplePNG(1)
        let after = samplePNG(2)
        let h = try Harness(binaryFiles: [("assets/photo.png", before)])
        #expect(await h.sync() == .idle)
        await h.fake.commitRemoteBinary([("assets/photo.png", after)])
        #expect(await h.sync() == .idle)
        #expect(h.localData("assets/photo.png") == after)
        #expect(h.attention().isEmpty)
    }

    @Test func aLocalAttachmentEditIsPushed() async throws {
        let before = samplePNG(1)
        let after = samplePNG(2)
        let h = try Harness(binaryFiles: [("assets/photo.png", before)])
        #expect(await h.sync() == .idle)
        try h.store.saveAttachment(path: "assets/photo.png", data: after)
        #expect(h.store.journal.file("assets/photo.png")?.dirty == true)
        #expect(await h.sync() == .idle)
        #expect(await h.fake.data("assets/photo.png") == after)
        #expect(h.store.journal.file("assets/photo.png")?.dirty == false)
    }

    @Test func simultaneousAttachmentEditsKeepTheLoserAsAConflictCopy() async throws {
        let base = samplePNG(0)
        let mine = samplePNG(1)
        let theirs = samplePNG(2)
        let one = try Harness(binaryFiles: [("assets/photo.png", base)])
        #expect(await one.sync() == .idle)
        let two = try one.secondDevice()
        #expect(await two.sync() == .idle)

        try one.store.saveAttachment(path: "assets/photo.png", data: mine)
        try two.store.saveAttachment(path: "assets/photo.png", data: theirs)
        #expect(await two.sync() == .idle, "the other device lands first")
        #expect(await one.sync() == .needsAttention(1), "pulling it turns my binary edit into a conflict copy")

        #expect(one.localData("assets/photo.png") == theirs)
        #expect(await one.fake.data("assets/photo.png") == theirs)
        let copies = one.store.journal.allFiles().filter { $0.path.hasPrefix("attachments/conflict-") && $0.path.hasSuffix(".png") }
        #expect(copies.count == 1)
        if let copy = copies.first {
            #expect(one.localData(copy.path) == mine)
            #expect(await one.fake.data(copy.path) == mine, "the copy is pushed too")
        }
        let attention = one.attention()
        #expect(attention.count == 1)
        #expect(attention.first?.path == "assets/photo.png")
        #expect(attention.first?.detail == "binary-conflict")
        #expect(attention.first?.reason == "conflict-copy")
    }

    @Test func reconcileRestoresAnUnsyncedAttachmentDeleteFromTheOutbox() throws {
        let h = try Harness(binaryFiles: [])
        let png = samplePNG(9)
        let outcome = try h.store.importAttachment(data: png, suggestedName: "fragile.png")
        guard case let .imported(path) = outcome else {
            Issue.record("image import was skipped: \(outcome)")
            return
        }
        let url = try h.store.files.url(for: path)
        try FileManager.default.removeItem(at: url)
        try h.store.reconcile()
        #expect(h.localData(path) == png, "binary journal payloads are durable bytes, not UTF-8 text")
    }
}
