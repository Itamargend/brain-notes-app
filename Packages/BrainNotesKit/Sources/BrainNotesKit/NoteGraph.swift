import Foundation

/// The display data one note contributes to the graph. Titles and folders come from the search index; links come
/// from the already resolved backlink index, so building a graph never reparses note text.
public struct NoteGraphInput: Sendable, Hashable {
    public var path: String
    public var title: String
    public var folder: String

    public init(path: String, title: String, folder: String) {
        self.path = path
        self.title = title
        self.folder = folder
    }
}

public struct NoteGraphNode: Sendable, Hashable, Identifiable {
    public var id: String { path }
    public var path: String
    public var title: String
    public var folder: String
    /// Number of distinct neighboring notes, counting incoming and outgoing links together.
    public var degree: Int

    public init(path: String, title: String, folder: String, degree: Int) {
        self.path = path
        self.title = title
        self.folder = folder
        self.degree = degree
    }
}

/// One undirected connection. `source` is always the byte-wise lower path so equal connections compare equal no
/// matter which note contained the wikilink.
public struct NoteGraphEdge: Sendable, Hashable, Identifiable {
    public var source: String
    public var target: String
    public var id: String { source + "\u{1F}" + target }

    public init(source: String, target: String) {
        if NoteGraph.byteWiseLess(target, source) {
            self.source = target
            self.target = source
        } else {
            self.source = source
            self.target = target
        }
    }
}

/// A small immutable graph snapshot: visible notes as nodes, resolved wikilinks between them as deduplicated
/// undirected edges. Unresolved links, links to hidden/internal notes and self-links never enter it.
public struct NoteGraph: Sendable, Equatable {
    public var nodes: [NoteGraphNode]
    public var edges: [NoteGraphEdge]
    private var neighborsByPath: [String: Set<String>]

    public init(notes: [NoteGraphInput], index: BacklinkIndex) {
        let inputs = Self.uniqueSorted(notes)
        let visiblePaths = Set(inputs.map(\.path))
        var undirected = Set<NoteGraphEdge>()

        for input in inputs {
            for outgoing in index.links(from: input.path) {
                guard let target = outgoing.target,
                      target != input.path,
                      visiblePaths.contains(target) else { continue }
                undirected.insert(NoteGraphEdge(source: input.path, target: target))
            }
        }

        let sortedEdges = undirected.sorted { lhs, rhs in
            if lhs.source != rhs.source { return Self.byteWiseLess(lhs.source, rhs.source) }
            return Self.byteWiseLess(lhs.target, rhs.target)
        }
        var degrees: [String: Int] = [:]
        var neighbors: [String: Set<String>] = [:]
        for input in inputs {
            degrees[input.path] = 0
            neighbors[input.path] = []
        }
        for edge in sortedEdges {
            degrees[edge.source, default: 0] += 1
            degrees[edge.target, default: 0] += 1
            neighbors[edge.source, default: []].insert(edge.target)
            neighbors[edge.target, default: []].insert(edge.source)
        }

        self.edges = sortedEdges
        self.nodes = inputs.map { input in
            NoteGraphNode(path: input.path, title: input.title, folder: input.folder, degree: degrees[input.path] ?? 0)
        }
        self.neighborsByPath = neighbors
    }

    public func neighbors(of path: String) -> Set<String> {
        neighborsByPath[path] ?? []
    }

    private static func uniqueSorted(_ notes: [NoteGraphInput]) -> [NoteGraphInput] {
        var seen = Set<String>()
        return notes
            .sorted { lhs, rhs in
                if lhs.path != rhs.path { return byteWiseLess(lhs.path, rhs.path) }
                if lhs.title != rhs.title { return byteWiseLess(lhs.title, rhs.title) }
                return byteWiseLess(lhs.folder, rhs.folder)
            }
            .filter { seen.insert($0.path).inserted }
    }

    static func byteWiseLess(_ lhs: String, _ rhs: String) -> Bool {
        Array(lhs.utf8).lexicographicallyPrecedes(Array(rhs.utf8))
    }
}

public struct GraphPoint: Sendable, Hashable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public static let zero = GraphPoint(x: 0, y: 0)
}

public struct NoteGraphLayout: Sendable, Equatable {
    public var positions: [String: GraphPoint]

    public init(positions: [String: GraphPoint]) {
        self.positions = positions
    }
}

/// The laid-out graph handed to the UI in one immutable value.
public struct NoteGraphSnapshot: Sendable, Equatable {
    public var graph: NoteGraph
    public var layout: NoteGraphLayout

    public init(graph: NoteGraph, layout: NoteGraphLayout) {
        self.graph = graph
        self.layout = layout
    }

    public init(notes: [NoteGraphInput], index: BacklinkIndex, iterations: Int = 100) {
        let graph = NoteGraph(notes: notes, index: index)
        self.init(graph: graph, layout: NoteGraphLayoutEngine.layout(graph: graph, iterations: iterations))
    }
}

/// Deterministic small force layout: golden-angle spiral seed, pairwise repulsion, edge springs and a gentle pull
/// toward the center. There is deliberately no random source; the same graph settles into the same positions every
/// time it is opened. Isolated notes finish on a quiet outer spiral so they neither collapse into the center nor
/// obscure linked clusters.
public enum NoteGraphLayoutEngine {
    public static func layout(graph: NoteGraph, iterations: Int = 100) -> NoteGraphLayout {
        let ordered = graph.nodes
        guard !ordered.isEmpty else { return NoteGraphLayout(positions: [:]) }
        guard ordered.count > 1 else {
            return NoteGraphLayout(positions: [ordered[0].path: .zero])
        }

        let goldenAngle = 2.399963229728653
        var points = ordered.enumerated().map { index, _ in
            let radius = 30.0 * Double(index + 1).squareRoot()
            let angle = Double(index) * goldenAngle
            return GraphPoint(x: cos(angle) * radius, y: sin(angle) * radius)
        }
        var velocities = Array(repeating: GraphPoint.zero, count: points.count)
        let indexByPath = Dictionary(uniqueKeysWithValues: ordered.enumerated().map { ($0.element.path, $0.offset) })
        let edgeIndexes = graph.edges.compactMap { edge -> (Int, Int)? in
            guard let source = indexByPath[edge.source], let target = indexByPath[edge.target] else { return nil }
            return (source, target)
        }

        let steps = max(1, iterations)
        let repulsion = 2800.0
        let springLength = 125.0
        let springStrength = 0.018
        let gravity = 0.0015
        let damping = 0.72

        for step in 0..<steps {
            var forces = Array(repeating: GraphPoint.zero, count: points.count)

            for i in 0..<points.count {
                for j in (i + 1)..<points.count {
                    var dx = points[i].x - points[j].x
                    var dy = points[i].y - points[j].y
                    var distanceSquared = dx * dx + dy * dy
                    if distanceSquared < 0.01 {
                        dx = Double(i - j) * 0.1
                        dy = 0.1
                        distanceSquared = dx * dx + dy * dy
                    }
                    let distance = distanceSquared.squareRoot()
                    let strength = repulsion / distanceSquared
                    let fx = dx / distance * strength
                    let fy = dy / distance * strength
                    forces[i].x += fx
                    forces[i].y += fy
                    forces[j].x -= fx
                    forces[j].y -= fy
                }
            }

            for (source, target) in edgeIndexes {
                let dx = points[target].x - points[source].x
                let dy = points[target].y - points[source].y
                let distance = max((dx * dx + dy * dy).squareRoot(), 0.01)
                let strength = (distance - springLength) * springStrength
                let fx = dx / distance * strength
                let fy = dy / distance * strength
                forces[source].x += fx
                forces[source].y += fy
                forces[target].x -= fx
                forces[target].y -= fy
            }

            let cooling = 1.0 - (0.65 * Double(step) / Double(max(steps - 1, 1)))
            let stepLimit = 4.0 + 16.0 * cooling
            for i in 0..<points.count {
                forces[i].x -= points[i].x * gravity
                forces[i].y -= points[i].y * gravity

                velocities[i].x = (velocities[i].x + forces[i].x) * damping
                velocities[i].y = (velocities[i].y + forces[i].y) * damping

                var moveX = velocities[i].x * cooling
                var moveY = velocities[i].y * cooling
                let moveLength = (moveX * moveX + moveY * moveY).squareRoot()
                if moveLength > stepLimit {
                    let scale = stepLimit / moveLength
                    moveX *= scale
                    moveY *= scale
                }
                points[i].x += moveX
                points[i].y += moveY
            }
        }

        placeIsolatedNodes(in: graph, points: &points)

        var positions: [String: GraphPoint] = [:]
        positions.reserveCapacity(ordered.count)
        for (index, node) in ordered.enumerated() {
            positions[node.path] = points[index]
        }
        return NoteGraphLayout(positions: positions)
    }

    private static func placeIsolatedNodes(in graph: NoteGraph, points: inout [GraphPoint]) {
        let ordered = graph.nodes
        var connectedRadius = 0.0
        for (index, node) in ordered.enumerated() where node.degree > 0 {
            let point = points[index]
            connectedRadius = max(connectedRadius, (point.x * point.x + point.y * point.y).squareRoot())
        }

        let goldenAngle = 2.399963229728653
        var isolatedIndex = 0
        for (index, node) in ordered.enumerated() where node.degree == 0 {
            let radius: Double
            if graph.edges.isEmpty {
                radius = 44.0 * Double(isolatedIndex + 1).squareRoot()
            } else {
                radius = max(150.0, connectedRadius + 120.0) + 30.0 * Double(isolatedIndex + 1).squareRoot()
            }
            let angle = 0.7 + Double(isolatedIndex) * goldenAngle
            points[index] = GraphPoint(x: cos(angle) * radius, y: sin(angle) * radius)
            isolatedIndex += 1
        }
    }
}
