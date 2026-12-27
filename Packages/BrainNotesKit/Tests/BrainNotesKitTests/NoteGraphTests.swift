import Foundation
import Testing
@testable import BrainNotesKit

@Suite struct NoteGraphTests {
    private func input(_ path: String, title: String? = nil, folder: String? = nil) -> NoteGraphInput {
        NoteGraphInput(
            path: path,
            title: title ?? LinkResolver.dropExtension(path).split(separator: "/").last.map(String.init) ?? path,
            folder: folder ?? LinkResolver.folder(of: path)
        )
    }

    @Test func buildsDeduplicatedUndirectedEdgesOnlyForResolvedVisibleNotes() {
        let index = BacklinkIndex(notes: [
            (path: "A.md", text: "# A\n[[B]] [[B|again]] [[A]] [[Ghost]]"),
            (path: "B.md", text: "[[a]]"),
            (path: "C.md", text: "[[Ghost]]"),
            (path: "D.md", text: "no links"),
        ])
        let graph = NoteGraph(notes: [
            input("D.md"),
            input("B.md"),
            input("A.md"),
            input("C.md"),
        ], index: index)

        #expect(graph.nodes.map(\.path) == ["A.md", "B.md", "C.md", "D.md"])
        #expect(graph.edges == [NoteGraphEdge(source: "A.md", target: "B.md")])
        #expect(graph.nodes.map(\.degree) == [1, 1, 0, 0])
        #expect(graph.neighbors(of: "A.md") == ["B.md"])
        #expect(graph.neighbors(of: "B.md") == ["A.md"])
        #expect(graph.neighbors(of: "C.md").isEmpty)
    }

    @Test func unresolvedAndOutOfSnapshotTargetsAreIgnored() {
        let index = BacklinkIndex(notes: [
            (path: "A.md", text: "[[B]] [[Missing]]"),
            (path: "B.md", text: ""),
        ])
        let withoutB = NoteGraph(notes: [input("A.md")], index: index)
        #expect(withoutB.edges.isEmpty)
        #expect(withoutB.nodes.first?.degree == 0)

        let withB = NoteGraph(notes: [input("A.md"), input("B.md")], index: index)
        #expect(withB.edges.count == 1)
    }

    @Test func layoutIsDeterministicRegardlessOfInputOrder() {
        let index = BacklinkIndex(notes: [
            (path: "A.md", text: "[[B]] [[C]]"),
            (path: "B.md", text: "[[C]]"),
            (path: "C.md", text: ""),
            (path: "D.md", text: ""),
        ])
        let forward = [input("A.md"), input("B.md"), input("C.md"), input("D.md")]
        let first = NoteGraphSnapshot(notes: forward, index: index, iterations: 60)
        let second = NoteGraphSnapshot(notes: Array(forward.reversed()), index: index, iterations: 60)

        #expect(first.graph == second.graph)
        #expect(first.layout == second.layout)
        #expect(first.layout.positions.count == 4)
        #expect(first.layout.positions.values.allSatisfy { $0.x.isFinite && $0.y.isFinite })
    }

    /// The bundled demo brain opens with a real linked cluster, not just isolated dots. This also proves that the
    /// fixture wikilinks resolve through the same suffix rules the editor uses.
    @Test func demoBrainFixturesProduceAConnectedGraph() throws {
        let folder = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/demo-brain", isDirectory: true)
        let fixtures = DemoBrain.load(from: folder)
        let inputs = fixtures.map { note in
            NoteGraphInput(
                path: note.path,
                title: NoteText.title(of: note.text, path: note.path),
                folder: SearchIndex.folder(of: note.path)
            )
        }
        let snapshot = NoteGraphSnapshot(notes: inputs, index: BacklinkIndex(notes: fixtures))
        let graph = snapshot.graph

        #expect(graph.nodes.count >= 40)
        #expect(graph.edges.count == 17)
        #expect(graph.neighbors(of: "projects/brain-notes-app.md").count == 8)
        #expect(graph.neighbors(of: "projects/brain-notes-app.md").contains("meetings/2026-10-28-design-review.md"))
        #expect(graph.neighbors(of: "reading/books/zz-shelf.md").contains("reading/books/01-zero-to-one.md"))
        #expect(graph.neighbors(of: "recipes/shakshuka.md") == ["recipes/lentil-soup.md", "recipes/overnight-oats.md"])
        #expect(graph.nodes.filter { $0.degree > 0 }.count == 20)
        #expect(Set(snapshot.layout.positions.keys) == Set(graph.nodes.map(\.path)))
        #expect(snapshot.layout.positions.values.allSatisfy { $0.x.isFinite && $0.y.isFinite })
    }

    @Test func isolatedNotesFallBackToAnExpandingSpiral() {
        let index = BacklinkIndex(notes: [
            (path: "A.md", text: ""),
            (path: "B.md", text: ""),
            (path: "C.md", text: ""),
            (path: "D.md", text: ""),
        ])
        let snapshot = NoteGraphSnapshot(notes: [input("A.md"), input("B.md"), input("C.md"), input("D.md")], index: index)
        let radii = snapshot.graph.nodes.compactMap { node -> Double? in
            guard let point = snapshot.layout.positions[node.path] else { return nil }
            return (point.x * point.x + point.y * point.y).squareRoot()
        }

        #expect(radii.count == 4)
        #expect(radii == radii.sorted())
        #expect(Set(radii).count == radii.count)
    }

    @Test func isolatedNotesStayOutsideTheConnectedCluster() {
        let index = BacklinkIndex(notes: [
            (path: "A.md", text: "[[B]]"),
            (path: "B.md", text: ""),
            (path: "C.md", text: ""),
            (path: "D.md", text: ""),
        ])
        let snapshot = NoteGraphSnapshot(notes: [input("A.md"), input("B.md"), input("C.md"), input("D.md")], index: index)
        func radius(_ path: String) -> Double {
            let point = snapshot.layout.positions[path] ?? .zero
            return (point.x * point.x + point.y * point.y).squareRoot()
        }

        let connectedRadius = max(radius("A.md"), radius("B.md"))
        #expect(radius("C.md") > connectedRadius + 100)
        #expect(radius("D.md") > connectedRadius + 100)
    }
}
