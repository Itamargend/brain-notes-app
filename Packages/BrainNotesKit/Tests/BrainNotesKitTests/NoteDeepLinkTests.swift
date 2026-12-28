import Foundation
import Testing
@testable import BrainNotesKit

@Suite struct NoteDeepLinkTests {
    private func url(_ s: String) -> URL {
        URL(string: s)!
    }

    @Test func parsesValidASCIIAndNestedPaths() {
        let simple = NoteDeepLink.parse(url("brainnotes://page/people/alex-rivera"))
        #expect(simple?.relativePath == "people/alex-rivera")
        #expect(simple?.candidateNotePath == "people/alex-rivera.md")

        let deep = NoteDeepLink.parse(url("brainnotes://page/projects/roadmap"))
        #expect(deep?.relativePath == "projects/roadmap")
        #expect(deep?.candidateNotePath == "projects/roadmap.md")

        let root = NoteDeepLink.parse(url("brainnotes://page/README"))
        #expect(root?.relativePath == "README")
        #expect(root?.candidateNotePath == "README.md")

        let spaced = NoteDeepLink.parse(url("brainnotes://page/My%20Folder/Project%20Notes"))
        #expect(spaced?.relativePath == "My Folder/Project Notes")
        #expect(spaced?.candidateNotePath == "My Folder/Project Notes.md")

        let inbox = NoteDeepLink.parse(url("brainnotes://page/_inbox/quick-capture"))
        #expect(inbox?.relativePath == "_inbox/quick-capture")

        let nestedUnderscore = NoteDeepLink.parse(url("brainnotes://page/projects/_internal/note"))
        #expect(nestedUnderscore?.relativePath == "projects/_internal/note")
        #expect(nestedUnderscore?.candidateNotePath == "projects/_internal/note.md")

        // A literal `%` in a note filename encodes as `%25` and round-trips cleanly.
        let pctURL = NoteDeepLink.url(forPath: "notes/100% done.md")
        #expect(pctURL?.absoluteString == "brainnotes://page/notes/100%25%20done")
        #expect(pctURL.flatMap(NoteDeepLink.parse)?.candidateNotePath == "notes/100% done.md")

        // Forgives a single trailing `.md` while keeping canonical relativePath without `.md`.
        let withExt = NoteDeepLink.parse(url("brainnotes://page/people/alex-rivera.md"))
        #expect(withExt?.relativePath == "people/alex-rivera")
        #expect(withExt?.candidateNotePath == "people/alex-rivera.md")
    }

    @Test func parsesPercentEncodedHebrewAndResolvesAcrossUnicodeNormalization() {
        let hebrew = "עברית/סודות-ועקרונות"
        let built = NoteDeepLink.url(forPath: hebrew + ".md")
        #expect(built != nil)
        #expect(built?.absoluteString.hasPrefix("brainnotes://page/") == true)
        #expect(built?.absoluteString.hasSuffix(".md") == false)

        let parsed = built.flatMap(NoteDeepLink.parse)
        #expect(parsed?.relativePath == hebrew)
        #expect(parsed?.candidateNotePath == hebrew + ".md")

        // Precomposed (NFC) link resolves against decomposed (NFD) indexed path and vice versa.
        let nfcNote = "עברית/שָׁלוֹם.md".precomposedStringWithCanonicalMapping
        let nfdLinkURL = NoteDeepLink.url(forPath: "עברית/שָׁלוֹם.md".decomposedStringWithCanonicalMapping)!
        let nfdParsed = NoteDeepLink.parse(nfdLinkURL)!
        #expect(nfdParsed.resolve(in: [nfcNote]) == nfcNote)

        // Case-insensitive resolution returns the repo's canonical path.
        let caseLink = NoteDeepLink.parse(url("brainnotes://page/PEOPLE/Alex-Rivera"))!
        #expect(caseLink.resolve(in: ["people/alex-rivera.md"]) == "people/alex-rivera.md")
    }

    @Test func rejectsUntrustedMalformedTraversalAndHiddenLinks() {
        let rejected = [
            // Wrong scheme / wrong host
            "https://page/people/alex-rivera",
            "http://page/people/alex-rivera",
            "file://page/people/alex-rivera",
            "brainnotes://setup",
            "brainnotes://setup/people/alex-rivera",
            "brainnotes://open/people/alex-rivera",
            "brainnotes:///people/alex-rivera",
            // Credentials, port, query, fragment (including empty trailing `?` and `#`)
            "brainnotes://user@page/people/alex-rivera",
            "brainnotes://user:pass@page/people/alex-rivera",
            "brainnotes://page:8080/people/alex-rivera",
            "brainnotes://page/people/alex-rivera?ref=1",
            "brainnotes://page/people/alex-rivera?",
            "brainnotes://page/people/alex-rivera#section",
            "brainnotes://page/people/alex-rivera#",
            // Empty, trailing slash, absolute / double slashes
            "brainnotes://page",
            "brainnotes://page/",
            "brainnotes://page//etc/passwd",
            "brainnotes://page/%2Fetc/passwd",
            "brainnotes://page/people/",
            "brainnotes://page/people//alex-rivera",
            // Traversal segments (raw and percent-encoded)
            "brainnotes://page/..",
            "brainnotes://page/.",
            "brainnotes://page/../secret",
            "brainnotes://page/people/../secret",
            "brainnotes://page/people/./alex-rivera",
            "brainnotes://page/%2e%2e/secret",
            "brainnotes://page/%2E%2E/secret",
            "brainnotes://page/.%2e/secret",
            "brainnotes://page/%2e./secret",
            "brainnotes://page/people/%2e/alex-rivera",
            // Backslashes, encoded slashes, NUL, invalid UTF-8, control / invisible chars
            "brainnotes://page/people%5Calex-rivera",
            "brainnotes://page/people%2Falex-rivera",
            "brainnotes://page/people/alex%00rivera",
            "brainnotes://page/people/bad%FFutf8",
            "brainnotes://page/people/line%0Abreak",
            "brainnotes://page/people/zwsp%E2%80%8Bname",
            // Hidden / policy-blocked folders & placeholders
            "brainnotes://page/.git/config",
            "brainnotes://page/.hidden",
            "brainnotes://page/private/secret",
            "brainnotes://page/_capture/draft",
            "brainnotes://page/_trash/deleted",
            "brainnotes://page/projects/_folder",
            "brainnotes://page/.md",
            "brainnotes://page/people/.md",
        ]

        for raw in rejected {
            if let parsedURL = URL(string: raw, encodingInvalidCharacters: false) {
                #expect(NoteDeepLink.parse(parsedURL) == nil, "must reject \(raw)")
            }
        }

        // Strict URL parsing rejects malformed percent escapes outright.
        #expect(URL(string: "brainnotes://page/people/bad%ZZescape", encodingInvalidCharacters: false) == nil)
        #expect(URL(string: "brainnotes://page/people/trunc%2", encodingInvalidCharacters: false) == nil)

        // Double-encoded traversal never decodes twice and never resolves to `secret.md`.
        if let doubleEncoded = URL(string: "brainnotes://page/%252e%252e/secret") {
            let resolved = NoteDeepLink.parse(doubleEncoded)?.resolve(in: ["secret.md", "people/secret.md"])
            #expect(resolved == nil)
        }
    }

    @Test func resolveRefusesHiddenPathsAndMissingNotes() {
        let link = NoteDeepLink.parse(url("brainnotes://page/people/alex-rivera"))!
        #expect(link.resolve(in: ["people/other.md", "README.md"]) == nil)
        #expect(link.resolve(in: []) == nil)
        #expect(NoteDeepLink.url(forPath: "_trash/old.md") == nil)
        #expect(NoteDeepLink.url(forPath: "projects/_folder.md") == nil)
        #expect(NoteDeepLink.url(forPath: "private/secrets.md") == nil)
        #expect(NoteDeepLink.universalURL(forPath: "_trash/old.md") == nil)
        #expect(NoteDeepLink.universalURL(forPath: "projects/_folder.md") == nil)
        #expect(NoteDeepLink.universalURL(forPath: "private/secrets.md") == nil)
    }

    @Test func parsesAndBuildsZeroKnowledgeUniversalLinks() {
        let simple = NoteDeepLink.parse(url("https://brain-notes-app.vercel.app/open#people/alex-rivera"))
        #expect(simple?.relativePath == "people/alex-rivera")
        #expect(simple?.candidateNotePath == "people/alex-rivera.md")

        let deep = NoteDeepLink.parse(url("https://brain-notes-app.vercel.app/open#projects/roadmap"))
        #expect(deep?.relativePath == "projects/roadmap")
        #expect(deep?.candidateNotePath == "projects/roadmap.md")

        let spaced = NoteDeepLink.parse(url("https://brain-notes-app.vercel.app/open#My%20Folder/Project%20Notes"))
        #expect(spaced?.relativePath == "My Folder/Project Notes")

        let withExt = NoteDeepLink.parse(url("https://brain-notes-app.vercel.app/open#people/alex-rivera.md"))
        #expect(withExt?.relativePath == "people/alex-rivera")

        let templates = NoteDeepLink.parse(url("https://brain-notes-app.vercel.app/open#_templates/daily"))
        #expect(templates?.relativePath == "_templates/daily")
        #expect(NoteDeepLink.universalURL(forPath: "_templates/daily.md") != nil)

        let builtASCII = NoteDeepLink.universalURL(forPath: "people/alex-rivera.md")
        #expect(builtASCII?.absoluteString == "https://brain-notes-app.vercel.app/open#people/alex-rivera")

        let hebrew = "עברית/סודות-ועקרונות"
        let builtHebrew = NoteDeepLink.universalURL(forPath: hebrew + ".md")
        #expect(builtHebrew?.absoluteString.hasPrefix("https://brain-notes-app.vercel.app/open#") == true)
        #expect(builtHebrew.flatMap(NoteDeepLink.parse)?.relativePath == hebrew)

        let pct = NoteDeepLink.universalURL(forPath: "notes/100% done.md")
        #expect(pct?.absoluteString == "https://brain-notes-app.vercel.app/open#notes/100%25%20done")
        #expect(pct.flatMap(NoteDeepLink.parse)?.candidateNotePath == "notes/100% done.md")
    }

    @Test func rejectsUntrustedMalformedTraversalAndWrongHostUniversalLinks() {
        let rejected = [
            // Non-HTTPS or wrong host
            "http://brain-notes-app.vercel.app/open#people/alex-rivera",
            "https://evil.example/open#people/alex-rivera",
            "https://brain-notes-app.vercel.app.evil.example/open#people/alex-rivera",
            "https://sub.brain-notes-app.vercel.app/open#people/alex-rivera",
            // Wrong path (path-based routes or extra segments must never be accepted)
            "https://brain-notes-app.vercel.app/#people/alex-rivera",
            "https://brain-notes-app.vercel.app/page/people/alex-rivera",
            "https://brain-notes-app.vercel.app/open/people/alex-rivera",
            "https://brain-notes-app.vercel.app/open/#people/alex-rivera",
            // Credentials, port, query, empty or double fragment
            "https://user:pass@brain-notes-app.vercel.app/open#people/alex-rivera",
            "https://brain-notes-app.vercel.app:443/open#people/alex-rivera",
            "https://brain-notes-app.vercel.app/open?x=1#people/alex-rivera",
            "https://brain-notes-app.vercel.app/open?#people/alex-rivera",
            "https://brain-notes-app.vercel.app/open#people/alex-rivera?x=1",
            "https://brain-notes-app.vercel.app/open",
            "https://brain-notes-app.vercel.app/open#",
            "https://brain-notes-app.vercel.app/open#people/alex-rivera#extra",
            // Leading/trailing/double slashes, traversal, encoding tricks
            "https://brain-notes-app.vercel.app/open#/people/alex-rivera",
            "https://brain-notes-app.vercel.app/open#people/alex-rivera/",
            "https://brain-notes-app.vercel.app/open#people//alex-rivera",
            "https://brain-notes-app.vercel.app/open#../secret",
            "https://brain-notes-app.vercel.app/open#people/../secret",
            "https://brain-notes-app.vercel.app/open#people/./alex-rivera",
            "https://brain-notes-app.vercel.app/open#%2e%2e/secret",
            "https://brain-notes-app.vercel.app/open#people%2Falex-rivera",
            "https://brain-notes-app.vercel.app/open#people%5Calex-rivera",
            "https://brain-notes-app.vercel.app/open#people/alex%00rivera",
            // Hidden / policy-blocked paths
            "https://brain-notes-app.vercel.app/open#.git/config",
            "https://brain-notes-app.vercel.app/open#private/secret",
            "https://brain-notes-app.vercel.app/open#_capture/draft",
            "https://brain-notes-app.vercel.app/open#_trash/deleted",
            "https://brain-notes-app.vercel.app/open#projects/_folder",
        ]

        for raw in rejected {
            if let parsedURL = URL(string: raw, encodingInvalidCharacters: false) {
                #expect(NoteDeepLink.parse(parsedURL) == nil, "must reject universal link \(raw)")
            }
        }
    }
}
