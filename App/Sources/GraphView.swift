import BrainNotesKit
import Foundation
import SwiftUI

private struct GraphPillPlacement: Identifiable {
    var node: NoteGraphNode
    var point: CGPoint
    var width: CGFloat

    var id: String { node.path }
}

/// Obsidian-style local graph for the whole visible vault: a quiet Canvas field underneath and a small LOD set of
/// real Liquid Glass note pills above it. The model and layout are immutable BrainNotesKit values; this view owns
/// only viewport, selection and promotion state.
struct GraphView: View {
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(\.colorScheme) private var colorScheme
    #if os(iOS)
    @Environment(\.inkwellOpenSidebar) private var openInkwellSidebar
    #endif

    @State private var snapshot: NoteGraphSnapshot?
    @State private var selectedPath: String?
    @State private var scale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var viewportSize: CGSize = .zero
    @State private var didInteract = false
    @State private var panStart: CGSize?
    @State private var lastPanEnd: Date?
    @State private var pinchStartScale: CGFloat?
    @State private var pinchStartOffset: CGSize?
    @State private var pinchAnchor: CGPoint?
    @GestureState private var isPanGestureActive = false

    fileprivate static let pillHeight: CGFloat = 36

    private let minimumScale: CGFloat = 0.15
    private let maximumScale: CGFloat = 3
    private let panActivationDistance: CGFloat = 6
    private let maximumMomentumThrow: CGFloat = 240
    private let postPanTapSuppression: TimeInterval = 0.15

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size

            graphContent(size: size)
                .onAppear {
                    viewportSize = proxy.size
                    if !didInteract { fitGraph(in: proxy.size) }
                }
                .onChange(of: proxy.size) { _, size in
                    viewportSize = size
                    if !didInteract { fitGraph(in: size) }
                }
                .task(id: app.backlinkRevision) {
                    let loaded = await app.makeGraphSnapshot()
                    guard !Task.isCancelled else { return }
                    snapshot = loaded
                    if let selectedPath, loaded?.graph.nodes.contains(where: { $0.path == selectedPath }) != true {
                        self.selectedPath = nil
                    }
                    if !didInteract {
                        fitGraph(in: size)
                    }
                }
        }
        .navigationTitle("Graph")
        .toolbarTitleDisplayMode(.inline)
        .toolbar { graphToolbar }
        .brainSurface(.editor)
    }

    @ToolbarContentBuilder
    private var graphToolbar: some ToolbarContent {
        #if os(iOS)
        if router.usesStack {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    openInkwellSidebar()
                } label: {
                    Label("Menu", systemImage: "line.3.horizontal")
                }
                .accessibilityIdentifier("inkwell.sidebar.open")
            }
        }
        #endif
        ToolbarItem(placement: .statusIcon) {
            SyncStatusButton()
        }
        .sharedBackgroundVisibility(.hidden)
        ToolbarItem(placement: .trailingAction) {
            Button {
                router.open(.settings)
            } label: {
                Label("Settings", systemImage: "gearshape")
            }
            .accessibilityIdentifier("settings.button")
        }
    }

    @ViewBuilder
    private func graphContent(size: CGSize) -> some View {
        let pills = promotedPills(size: size)
        ZStack {
            Color.clear
                .contentShape(Rectangle())

            Canvas { [snapshot, selectedPath, scale, offset, colorScheme, pills] context, canvasSize in
                Self.drawScene(
                    context: context,
                    size: canvasSize,
                    snapshot: snapshot,
                    selectedPath: selectedPath,
                    scale: scale,
                    offset: offset,
                    colorScheme: colorScheme,
                    pills: pills
                )
            }
            .allowsHitTesting(false)

            GlassEffectContainer(spacing: 8) {
                ZStack {
                    ForEach(pills) { placement in
                        GraphNodePill(
                            node: placement.node,
                            width: placement.width,
                            selected: placement.node.path == selectedPath,
                            neighbor: isNeighbor(placement.node.path),
                            dimmed: isDimmed(placement.node.path),
                            scale: pillScale,
                            inSection: isInTopLevelSection(placement.node.folder),
                            action: {
                                guard !tapIsSuppressedAfterPan else { return }
                                tapNode(placement.node)
                            }
                        )
                        .position(placement.point)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if snapshot == nil {
                ProgressView()
                    .controlSize(.large)
            } else if snapshot?.graph.nodes.isEmpty == true {
                ContentUnavailableView(
                    "No notes yet",
                    systemImage: "circle.hexagongrid",
                    description: Text("Notes you link together will appear here.")
                )
                .padding(28)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .simultaneousGesture(panGesture)
        .simultaneousGesture(tapGesture(size: size, pills: pills))
        .simultaneousGesture(magnifyGesture(size: size))
        .clipped()
        .overlay(alignment: .bottomTrailing) {
            if snapshot?.graph.nodes.isEmpty == false {
                fitButton
            }
        }
        .animation(.easeOut(duration: 0.16), value: selectedPath)
    }

    private var fitButton: some View {
        Button {
            fitGraph(in: viewportSize, animated: true)
        } label: {
            Image(systemName: "scope")
                .font(.system(size: 15, weight: .medium))
                .padding(11)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .padding(18)
        .accessibilityLabel(Text("Fit Graph"))
        .accessibilityIdentifier("graph.fit")
    }

    // MARK: drawing

    nonisolated private static func drawScene(
        context: GraphicsContext,
        size: CGSize,
        snapshot: NoteGraphSnapshot?,
        selectedPath: String?,
        scale: CGFloat,
        offset: CGSize,
        colorScheme: ColorScheme,
        pills: [GraphPillPlacement]
    ) {
        let ink = colorScheme == .dark ? Color.white : Color.black
        drawField(context: context, size: size, ink: ink, colorScheme: colorScheme)
        guard let snapshot else { return }

        for edge in snapshot.graph.edges {
            guard let source = snapshot.layout.positions[edge.source],
                  let target = snapshot.layout.positions[edge.target] else { continue }
            var line = Path()
            line.move(to: screenPoint(for: source, scale: scale, offset: offset, size: size))
            line.addLine(to: screenPoint(for: target, scale: scale, offset: offset, size: size))

            let connectedToSelection = selectedPath == edge.source || selectedPath == edge.target
            let color: Color
            let lineWidth: CGFloat
            if selectedPath == nil {
                color = ink.opacity(colorScheme == .dark ? 0.24 : 0.28)
                lineWidth = 0.95
            } else if connectedToSelection {
                color = Color.accentColor.opacity(0.72)
                lineWidth = 1.45
            } else {
                color = ink.opacity(0.075)
                lineWidth = 0.75
            }
            context.stroke(line, with: .color(color), lineWidth: lineWidth)
        }

        let promoted = Set(pills.map(\.node.path))
        let neighbors = selectedPath.map { snapshot.graph.neighbors(of: $0) } ?? []
        for node in snapshot.graph.nodes where !promoted.contains(node.path) {
            guard let graphPoint = snapshot.layout.positions[node.path] else { continue }
            let point = screenPoint(for: graphPoint, scale: scale, offset: offset, size: size)
            let radius: CGFloat = node.degree == 0 ? 2.6 : min(5.2, 3.0 + CGFloat(node.degree) * 0.25)
            let highlighted = node.path == selectedPath || neighbors.contains(node.path)
            let opacity: Double
            let color: Color
            if selectedPath == nil {
                opacity = node.degree == 0 ? 0.24 : 0.38
                color = ink
            } else if highlighted {
                opacity = 0.82
                color = Color.accentColor
            } else {
                opacity = 0.09
                color = ink
            }
            let rect = CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
            context.fill(Path(ellipseIn: rect), with: .color(color.opacity(opacity)))
        }
    }

    nonisolated private static func drawField(context: GraphicsContext, size: CGSize, ink: Color, colorScheme: ColorScheme) {
        var field = Path()
        let spacing = 44.0
        var x = 0.0
        while x <= Double(size.width) {
            var y = 0.0
            while y <= Double(size.height) {
                field.addEllipse(in: CGRect(x: x - 0.6, y: y - 0.6, width: 1.2, height: 1.2))
                y += spacing
            }
            x += spacing
        }
        context.fill(field, with: .color(ink.opacity(colorScheme == .dark ? 0.045 : 0.035)))
    }

    // MARK: LOD pills

    private var pillScale: CGFloat {
        min(max(0.72 + scale * 0.28, 0.78), 1.18)
    }

    private func promotedPills(size: CGSize) -> [GraphPillPlacement] {
        guard let snapshot, size.width > 0, size.height > 0 else { return [] }
        let nodes = snapshot.graph.nodes
        guard !nodes.isEmpty else { return [] }

        let order = Dictionary(uniqueKeysWithValues: nodes.enumerated().map { ($0.element.path, $0.offset) })
        let byPath = Dictionary(uniqueKeysWithValues: nodes.map { ($0.path, $0) })
        var required = Set<String>()
        if let selectedPath {
            required.insert(selectedPath)
            required.formUnion(snapshot.graph.neighbors(of: selectedPath))
        }

        var candidates = Set<String>()
        if nodes.count <= 30 {
            candidates.formUnion(nodes.map(\.path))
        } else {
            let byRelevance = nodes.sorted { lhs, rhs in
                if lhs.degree != rhs.degree { return lhs.degree > rhs.degree }
                return (order[lhs.path] ?? 0) < (order[rhs.path] ?? 0)
            }
            candidates.formUnion(byRelevance.prefix(24).map(\.path))

            if scale >= 1.25 {
                for node in nodes {
                    guard let point = snapshot.layout.positions[node.path].map({ screenPoint(for: $0, size: size) }) else { continue }
                    if point.x >= -160, point.x <= size.width + 160, point.y >= -120, point.y <= size.height + 120 {
                        candidates.insert(node.path)
                    }
                }
            }
            candidates.formUnion(required)
        }

        func promotionRank(_ node: NoteGraphNode) -> Int {
            if node.path == selectedPath { return 0 }
            if required.contains(node.path) { return 1 }
            return 2
        }
        let sorted = candidates.compactMap { byPath[$0] }.sorted { lhs, rhs in
            let lhsRank = promotionRank(lhs)
            let rhsRank = promotionRank(rhs)
            if lhsRank != rhsRank { return lhsRank < rhsRank }
            if lhs.degree != rhs.degree { return lhs.degree > rhs.degree }
            return (order[lhs.path] ?? 0) < (order[rhs.path] ?? 0)
        }
        let optionalLimit = nodes.count <= 30 ? nodes.count : 30
        var placements: [GraphPillPlacement] = []
        var optionalCount = 0

        for node in sorted {
            let isRequired = required.contains(node.path)
            if !isRequired, optionalCount >= optionalLimit { continue }
            guard let graphPoint = snapshot.layout.positions[node.path] else { continue }
            let placement = GraphPillPlacement(
                node: node,
                point: screenPoint(for: graphPoint, size: size),
                width: pillWidth(for: node)
            )
            if !isRequired, !pillIsPromotable(placement, in: size, requireFullVisibility: !didInteract) { continue }
            if overlapsExistingPill(placement, in: placements) { continue }
            placements.append(placement)
            if !isRequired { optionalCount += 1 }
        }
        return placements
    }

    private func pillWidth(for node: NoteGraphNode) -> CGFloat {
        min(176, max(88, 47 + CGFloat(node.title.count) * 7.1))
    }

    private func pillIsPromotable(_ placement: GraphPillPlacement, in size: CGSize, requireFullVisibility: Bool) -> Bool {
        if requireFullVisibility {
            return pillIsFullyVisible(placement, in: size)
        }
        return placement.point.x >= -160
            && placement.point.x <= size.width + 160
            && placement.point.y >= -120
            && placement.point.y <= size.height + 120
    }

    private func pillIsFullyVisible(_ placement: GraphPillPlacement, in size: CGSize) -> Bool {
        let halfWidth = placement.width * pillScale / 2 + 2
        let halfHeight = Self.pillHeight * pillScale / 2 + 2
        return placement.point.x >= halfWidth
            && placement.point.x <= size.width - halfWidth
            && placement.point.y >= halfHeight
            && placement.point.y <= size.height - halfHeight
    }

    private func overlapsExistingPill(_ candidate: GraphPillPlacement, in existing: [GraphPillPlacement]) -> Bool {
        let height = Self.pillHeight * pillScale
        let candidateWidth = candidate.width * pillScale
        for other in existing {
            let otherWidth = other.width * pillScale
            let xLimit = (candidateWidth + otherWidth) / 2 + 10
            let yLimit = height + 10
            if abs(candidate.point.x - other.point.x) < xLimit,
               abs(candidate.point.y - other.point.y) < yLimit {
                return true
            }
        }
        return false
    }

    /// Mirrors Home: a top-level folder counts as a section once it has a visible subfolder.
    private func isInTopLevelSection(_ folder: String) -> Bool {
        guard !folder.isEmpty else { return false }
        let top = folder.split(separator: "/").first.map(String.init) ?? folder
        return app.folders.contains { $0.isTopLevelSection && PathPolicy.sameLocation($0.path, top) }
    }

    private func isNeighbor(_ path: String) -> Bool {
        guard let selectedPath, let snapshot else { return false }
        return snapshot.graph.neighbors(of: selectedPath).contains(path)
    }

    private func isDimmed(_ path: String) -> Bool {
        guard let selectedPath else { return false }
        return path != selectedPath && !isNeighbor(path)
    }

    // MARK: viewport and interaction

    nonisolated private static func screenPoint(for graphPoint: GraphPoint, scale: CGFloat, offset: CGSize, size: CGSize) -> CGPoint {
        CGPoint(
            x: size.width / 2 + offset.width + CGFloat(graphPoint.x) * scale,
            y: size.height / 2 + offset.height + CGFloat(graphPoint.y) * scale
        )
    }

    private func screenPoint(for graphPoint: GraphPoint, size: CGSize) -> CGPoint {
        Self.screenPoint(for: graphPoint, scale: scale, offset: offset, size: size)
    }

    private func graphPoint(for screenPoint: CGPoint, size: CGSize) -> GraphPoint {
        GraphPoint(
            x: (Double(screenPoint.x) - Double(size.width) / 2 - Double(offset.width)) / Double(scale),
            y: (Double(screenPoint.y) - Double(size.height) / 2 - Double(offset.height)) / Double(scale)
        )
    }

    private func fitGraph(in size: CGSize, animated: Bool = false) {
        guard size.width > 1, size.height > 1,
              let snapshot, !snapshot.layout.positions.isEmpty else { return }
        let positions = fittingPositions(in: snapshot)
        let xs = positions.map(\.x)
        let ys = positions.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return }

        let padding = 96.0
        let contentWidth = max(maxX - minX + padding * 2, 260)
        let contentHeight = max(maxY - minY + padding * 2, 260)
        let fitted = min(Double(size.width) / contentWidth, Double(size.height) / contentHeight)
        let nextScale = min(max(CGFloat(fitted), minimumScale), 1.15)
        let centerX = CGFloat((minX + maxX) / 2)
        let centerY = CGFloat((minY + maxY) / 2)

        func apply() {
            scale = nextScale
            offset = CGSize(width: -centerX * nextScale, height: -centerY * nextScale)
            didInteract = false
        }
        if animated {
            withAnimation(.easeInOut(duration: 0.22), apply)
        } else {
            apply()
        }
    }

    private func fittingPositions(in snapshot: NoteGraphSnapshot) -> [GraphPoint] {
        let connected = snapshot.graph.nodes.compactMap { node -> GraphPoint? in
            guard node.degree > 0 else { return nil }
            return snapshot.layout.positions[node.path]
        }
        return connected.count >= 2 ? connected : Array(snapshot.layout.positions.values)
    }

    private var panGesture: some Gesture {
        DragGesture(minimumDistance: panActivationDistance)
            .updating($isPanGestureActive) { _, isActive, _ in
                isActive = true
            }
            .onChanged { value in
                guard pinchStartScale == nil else { return }
                if panStart == nil {
                    panStart = offset
                }
                guard let start = panStart else { return }
                didInteract = true
                offset = CGSize(
                    width: start.width + value.translation.width,
                    height: start.height + value.translation.height
                )
            }
            .onEnded { value in
                finishPan(value)
            }
    }

    private func tapGesture(size: CGSize, pills: [GraphPillPlacement]) -> some Gesture {
        SpatialTapGesture()
            .onEnded { value in
                handleTap(at: value.location, size: size, pills: pills)
            }
    }

    private func magnifyGesture(size: CGSize) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                if pinchStartScale == nil {
                    pinchStartScale = scale
                    pinchStartOffset = offset
                    pinchAnchor = CGPoint(
                        x: value.startAnchor.x * size.width,
                        y: value.startAnchor.y * size.height
                    )
                    panStart = nil
                }
                guard let startScale = pinchStartScale,
                      let startOffset = pinchStartOffset,
                      let anchor = pinchAnchor,
                      startScale > 0 else { return }

                let nextScale = min(max(startScale * value.magnification, minimumScale), maximumScale)
                let anchorGraphX = (anchor.x - size.width / 2 - startOffset.width) / startScale
                let anchorGraphY = (anchor.y - size.height / 2 - startOffset.height) / startScale
                scale = nextScale
                offset = CGSize(
                    width: anchor.x - size.width / 2 - anchorGraphX * nextScale,
                    height: anchor.y - size.height / 2 - anchorGraphY * nextScale
                )
                didInteract = true
            }
            .onEnded { _ in
                pinchStartScale = nil
                pinchStartOffset = nil
                pinchAnchor = nil
            }
    }

    private func finishPan(_ value: DragGesture.Value) {
        guard let start = panStart else { return }
        panStart = nil
        lastPanEnd = Date()

        let endOffset = CGSize(
            width: start.width + value.translation.width,
            height: start.height + value.translation.height
        )
        offset = endOffset

        let throwWidth = clampedThrow(value.predictedEndTranslation.width - value.translation.width)
        let throwHeight = clampedThrow(value.predictedEndTranslation.height - value.translation.height)
        guard abs(throwWidth) > 0.5 || abs(throwHeight) > 0.5 else { return }

        withAnimation(.easeOut(duration: 0.42)) {
            offset = CGSize(
                width: endOffset.width + throwWidth,
                height: endOffset.height + throwHeight
            )
        }
    }

    private func clampedThrow(_ value: CGFloat) -> CGFloat {
        min(max(value, -maximumMomentumThrow), maximumMomentumThrow)
    }

    private var tapIsSuppressedAfterPan: Bool {
        if isPanGestureActive { return true }
        guard let lastPanEnd else { return false }
        return Date().timeIntervalSince(lastPanEnd) < postPanTapSuppression
    }

    private func handleTap(at location: CGPoint, size: CGSize, pills: [GraphPillPlacement]) {
        guard !tapIsSuppressedAfterPan else { return }
        guard hitPill(at: location, pills: pills) == nil else { return }
        if let node = hitNode(at: location, size: size, pills: pills) {
            tapNode(node)
        } else {
            selectedPath = nil
        }
    }

    private func hitPill(at location: CGPoint, pills: [GraphPillPlacement]) -> GraphPillPlacement? {
        pills.first { placement in
            let halfWidth = placement.width * pillScale / 2
            let halfHeight = Self.pillHeight * pillScale / 2
            return abs(location.x - placement.point.x) <= halfWidth
                && abs(location.y - placement.point.y) <= halfHeight
        }
    }

    /// Dot hit-testing happens in graph coordinates, so its target size stays constant in screen points at every zoom.
    private func hitNode(at location: CGPoint, size: CGSize, pills: [GraphPillPlacement]) -> NoteGraphNode? {
        guard let snapshot else { return nil }
        let graphLocation = graphPoint(for: location, size: size)
        let threshold = 18.0 / Double(scale)
        let pillPaths = Set(pills.map(\.node.path))
        var best: (node: NoteGraphNode, distance: Double)?

        for node in snapshot.graph.nodes where !pillPaths.contains(node.path) {
            guard let point = snapshot.layout.positions[node.path] else { continue }
            let dx = point.x - graphLocation.x
            let dy = point.y - graphLocation.y
            let distance = (dx * dx + dy * dy).squareRoot()
            guard distance <= threshold else { continue }
            if best == nil || distance < (best?.distance ?? .greatestFiniteMagnitude) {
                best = (node, distance)
            }
        }
        return best?.node
    }

    private func tapNode(_ node: NoteGraphNode) {
        if selectedPath == node.path {
            let path = node.path
            Task {
                await app.openLinkedNote(path: path, router: router)
            }
        } else {
            selectedPath = node.path
        }
    }
}

private struct GraphNodePill: View {
    let node: NoteGraphNode
    let width: CGFloat
    let selected: Bool
    let neighbor: Bool
    let dimmed: Bool
    let scale: CGFloat
    /// The note's top-level folder is a Home section (a top-level folder with subfolders).
    let inSection: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: 12)
                    .accessibilityHidden(true)
                Text(node.title)
                    .font(.system(size: 13, weight: selected ? .semibold : .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: max(32, width - 46), alignment: .leading)
            }
            .padding(.horizontal, 14)
            .frame(width: width, height: GraphView.pillHeight)
            .foregroundStyle(foreground)
            .clipShape(Capsule(style: .continuous))
            .glassEffect(glass, in: .capsule)
            .scaleEffect(scale)
            .opacity(dimmed ? 0.36 : 1)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(node.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("graph.node.\(node.path)")
    }

    private var symbol: String {
        if PathPolicy.isInInbox(node.path) { return "tray" }
        guard !node.folder.isEmpty else { return "note.text" }
        return inSection ? "rectangle.3.group" : "folder"
    }

    private var foreground: Color {
        if dimmed { return .secondary }
        if selected || neighbor { return .primary }
        return .primary.opacity(0.88)
    }

    private var glass: Glass {
        if selected {
            return .regular.tint(Color.accentColor.opacity(0.34)).interactive()
        }
        if neighbor {
            return .regular.tint(Color.accentColor.opacity(0.18)).interactive()
        }
        return .regular.interactive()
    }
}
