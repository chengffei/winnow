import AppKit
import WinnowCore
import SwiftUI

/// Shows what takes up space in the locations as rings: the middle is the folder you are in,
/// each ring further out is one level deeper. Click a folder to go into it, the middle to go back up.
struct SpaceView: View {
    @State private var folders: [String]
    @State private var result: DiskUsage.Result?
    @State private var focus: DiskUsage.Node?
    @State private var hovered: DiskUsage.Node?
    @State private var selection = Set<ObjectIdentifier>()
    @State private var progress: DiskUsage.Progress?
    @State private var counted: (folders: Int, bytes: UInt64) = (0, 0)
    @State private var trashing: DiskUsage.Node?
    @State private var message: String?
    /// Nodes are classes; this changes whenever the tree does, so the page redraws.
    @State private var version = 0

    /// Snapshot mode passes its own tree and must not read folders or saved state.
    private let demo: Bool

    init(folders: [String]? = nil, demo: DiskUsage.Node? = nil) {
        self.demo = demo != nil
        let saved = demo == nil ? UserDefaults.standard.stringArray(forKey: "spaceFolders") : nil
        _folders = State(initialValue: folders ?? saved ?? [NSHomeDirectory()])
        _result = State(initialValue: demo.map { DiskUsage.Result(root: $0, unreadable: []) })
        _focus = State(initialValue: demo)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            form
                .padding(.horizontal, 36)
                .padding(.top, 28)
                .padding(.bottom, 16)
                .frame(maxWidth: 880, alignment: .leading)
            Divider()
            content
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
        .navigationTitle(L("Space Used"))
        .onChange(of: folders) { _, new in
            if !demo { UserDefaults.standard.set(new, forKey: "spaceFolders") }
        }
        .alert(L("Move “%@” to the Trash?", trashing.map(Self.title) ?? ""),
               isPresented: Binding(get: { trashing != nil }, set: { if !$0 { trashing = nil } })) {
            Button(L("Move to Trash"), role: .destructive) { if let node = trashing { trash(node) } }
            Button(L("Cancel"), role: .cancel) {}
        } message: {
            Text(L("%@ is freed once you empty the Trash.", Fmt.bytes(trashing?.size ?? 0)))
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("Shows which folders and files take up the most space. Click a ring to go into a folder."))
                .font(.callout).foregroundStyle(.secondary)
            FolderList(folders: $folders)
            HStack {
                Spacer()
                if progress != nil {
                    Button(L("Stop")) {
                        // A folder on a drive that stopped answering can hold the walk up; do not wait for it.
                        progress?.cancel()
                        progress = nil
                    }
                } else {
                    Button(result == nil ? L("Scan") : L("Scan Again"), action: scan)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .disabled(folders.isEmpty)
                }
            }
        }
    }

    @ViewBuilder private var content: some View {
        if progress != nil {
            VStack(spacing: 10) {
                ProgressView()
                Text(L("%ld folders read, %@ so far…", counted.folders, Fmt.bytes(counted.bytes)))
                    .font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let focus {
            VStack(spacing: 0) {
                crumbs(focus)
                Divider()
                HStack(spacing: 0) {
                    Sunburst(focus: focus, hovered: $hovered, version: version, open: open)
                        .contextMenu { if let hovered { menu(hovered) } }
                        .padding(24)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    Divider()
                    list(focus)
                        .frame(width: 380)
                }
            }
        } else {
            ContentUnavailableView(L("Not Scanned Yet"), systemImage: "chart.pie",
                                   description: Text(L("Add a location and click Scan.")))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: Path and list

    private func crumbs(_ focus: DiskUsage.Node) -> some View {
        HStack(spacing: 2) {
            ForEach(focus.lineage) { node in
                if node.parent != nil {
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                }
                Button(node.name.isEmpty ? L("All Locations") : node.name) { open(node) }
                    .buttonStyle(.borderless)
                    .fontWeight(node === focus ? .semibold : .regular)
                    .foregroundStyle(node === focus ? .primary : .secondary)
                    .lineLimit(1)
            }
            Spacer()
            Text(Fmt.bytes(focus.size)).font(.callout).foregroundStyle(.secondary).monospacedDigit()
        }
        .padding(.horizontal, 24).padding(.vertical, 10)
    }

    private func list(_ focus: DiskUsage.Node) -> some View {
        List(focus.children, selection: $selection) { node in
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Sunburst.color(node, top: focus.children.firstIndex { $0 === node } ?? 0, depth: 1))
                    .frame(width: 10, height: 10)
                Image(systemName: node.isOther ? "doc.on.doc" : node.isFolder ? "folder" : "doc")
                    .foregroundStyle(.secondary).frame(width: 16)
                VStack(alignment: .leading, spacing: 3) {
                    Text(Self.title(node)).lineLimit(1).truncationMode(.middle)
                    GeometryReader { geo in
                        Capsule().fill(Color.primary.opacity(0.08))
                            .overlay(alignment: .leading) {
                                Capsule().fill(Color.accentColor.opacity(0.7))
                                    .frame(width: geo.size.width * Self.share(node, of: focus))
                            }
                    }
                    .frame(height: 3)
                }
                Text(Fmt.bytes(node.size)).font(.callout).foregroundStyle(.secondary).monospacedDigit()
                    .frame(minWidth: 64, alignment: .trailing)
            }
            .padding(.vertical, 2)
            .id("\(ObjectIdentifier(node).hashValue)-\(version)")
        }
        .contextMenu(forSelectionType: ObjectIdentifier.self) { ids in
            if let node = focus.children.first(where: { ids.contains($0.id) }) { menu(node) }
        } primaryAction: { ids in
            if let node = focus.children.first(where: { ids.contains($0.id) }) {
                if node.isFolder { open(node) } else if !node.isOther { Finder.show([node.path]) }
            }
        }
    }

    @ViewBuilder private func menu(_ node: DiskUsage.Node) -> some View {
        if node.isFolder, !node.children.isEmpty {
            Button(L("Open")) { open(node) }
        }
        if !node.path.isEmpty {
            Button(L("Show in Finder")) { Finder.show([node.path]) }
        }
        if Self.canTrash(node) {
            Divider()
            Button(L("Move to Trash…")) { trashing = node }
        }
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                Text(message ?? footerText).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                    .help(result?.unreadable.prefix(30).joined(separator: "\n") ?? "")
                Spacer()
                if let focus, let node = selected(focus) {
                    Button(L("Show in Finder")) { Finder.show([node.path]) }
                        .disabled(node.path.isEmpty)
                    Button(L("Move to Trash…")) { trashing = node }
                        .disabled(!Self.canTrash(node))
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
        }
        .background(.bar)
    }

    private var footerText: String {
        guard let result else { return L("Sizes are the space files take on disk, hidden files included.") }
        let total = L("%@ in %ld files.", Fmt.bytes(result.root.size), result.root.files)
        return result.unreadable.isEmpty ? total : total + " " + L("%ld folders could not be read.", result.unreadable.count)
    }

    private func selected(_ focus: DiskUsage.Node) -> DiskUsage.Node? {
        focus.children.first { selection.contains($0.id) }
    }

    static func title(_ node: DiskUsage.Node) -> String {
        node.isOther ? L("%ld smaller files", node.files) : node.name.isEmpty ? L("All Locations") : node.name
    }

    static func share(_ node: DiskUsage.Node, of focus: DiskUsage.Node) -> CGFloat {
        focus.size == 0 ? 0 : CGFloat(Double(node.size) / Double(focus.size))
    }

    /// The locations themselves and the gathered small files cannot be trashed from here.
    static func canTrash(_ node: DiskUsage.Node) -> Bool {
        !node.isOther && !node.path.isEmpty && node.parent?.path.isEmpty == false
    }

    // MARK: Actions

    private func open(_ node: DiskUsage.Node) {
        guard node.isFolder else { return }
        focus = node
        hovered = nil
        selection = []
    }

    private func scan() {
        let roots = folders, watch = DiskUsage.Progress()
        progress = watch
        counted = (0, 0)
        message = nil
        let ticker = Task {
            while !Task.isCancelled {
                counted = (watch.folders, watch.bytes)
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
        Task {
            let done = await Task.detached { DiskUsage.scan(roots, progress: watch) }.value
            ticker.cancel()
            guard progress === watch else { return }
            if let done {
                result = done
                focus = done.root
                selection = []
                version += 1
            }
            progress = nil
        }
    }

    private func trash(_ node: DiskUsage.Node) {
        trashing = nil
        do {
            try FileManager.default.trashItem(at: URL(fileURLWithPath: node.path), resultingItemURL: nil)
            DiskUsage.remove(node)
            selection = []
            hovered = nil
            version += 1
            message = L("Moved “%@” to the Trash; %@ is freed once you empty it.", node.name, Fmt.bytes(node.size))
        } catch {
            message = L("Could not move “%@” to the Trash: %@", node.name, error.localizedDescription)
        }
    }
}

/// The rings. Each ring is one level below the middle; a segment's angle is its share of the middle folder.
struct Sunburst: View {
    let focus: DiskUsage.Node
    @Binding var hovered: DiskUsage.Node?
    let version: Int
    let open: (DiskUsage.Node) -> Void

    static let rings = 4
    /// Segments narrower than this many radians are left out; they would be slivers.
    static let thinnest = 0.006

    struct Segment {
        let node: DiskUsage.Node
        let depth: Int
        let start: Double
        let end: Double
        /// Which of the middle folder's children this lies under, for its color.
        let top: Int
    }

    struct Geometry {
        let center: CGPoint
        let hole: CGFloat
        let ring: CGFloat

        init(_ size: CGSize) {
            let radius = min(size.width, size.height) / 2
            center = CGPoint(x: size.width / 2, y: size.height / 2)
            hole = radius * 0.3
            ring = (radius - hole - 2) / CGFloat(Sunburst.rings)
        }
    }

    var body: some View {
        let segments = Self.segments(focus)
        GeometryReader { geo in
            let g = Geometry(geo.size)
            ZStack {
                Canvas { context, _ in
                    // Nothing left inside: a pale ring, so the page does not look broken.
                    if segments.isEmpty {
                        var ring = Path()
                        ring.addEllipse(in: CGRect(x: g.center.x - g.hole - g.ring, y: g.center.y - g.hole - g.ring,
                                                   width: 2 * (g.hole + g.ring), height: 2 * (g.hole + g.ring)))
                        ring.addEllipse(in: CGRect(x: g.center.x - g.hole, y: g.center.y - g.hole, width: 2 * g.hole, height: 2 * g.hole))
                        context.fill(ring, with: .color(Color(white: 0.9)), style: FillStyle(eoFill: true))
                    }
                    for s in segments {
                        let inner = g.hole + CGFloat(s.depth - 1) * g.ring + 1
                        var path = Path()
                        path.addArc(center: g.center, radius: inner + g.ring - 1, startAngle: .radians(s.start - .pi / 2),
                                    endAngle: .radians(s.end - .pi / 2), clockwise: false)
                        path.addArc(center: g.center, radius: inner, startAngle: .radians(s.end - .pi / 2),
                                    endAngle: .radians(s.start - .pi / 2), clockwise: true)
                        path.closeSubpath()
                        context.fill(path, with: .color(Self.color(s.node, top: s.top, depth: s.depth, hovered: s.node === hovered)))
                        context.stroke(path, with: .color(.white), lineWidth: 1)
                    }
                }
                center(g)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): hovered = Self.hit(point, g, segments)
                case .ended: hovered = nil
                }
            }
            .gesture(SpatialTapGesture().onEnded { tap in
                if let node = Self.hit(tap.location, g, segments) {
                    open(node)
                } else if hypot(tap.location.x - g.center.x, tap.location.y - g.center.y) < g.hole, let up = focus.parent {
                    open(up)
                }
            })
        }
        .aspectRatio(1, contentMode: .fit)
        .id(version)
    }

    private func center(_ g: Geometry) -> some View {
        let node = hovered ?? focus
        return VStack(spacing: 2) {
            Text(SpaceView.title(node)).font(.headline).lineLimit(2).multilineTextAlignment(.center)
            Text(Fmt.bytes(node.size)).font(.title3.weight(.semibold)).monospacedDigit()
            if node !== focus, focus.size > 0 {
                Text(L("%@ of this folder", (Double(node.size) / Double(focus.size)).formatted(.percent.precision(.fractionLength(0...1)))))
                    .font(.caption).foregroundStyle(.secondary)
            } else if focus.children.isEmpty {
                Text(L("Empty")).font(.caption).foregroundStyle(.secondary)
            }
            if focus.parent != nil, node === focus {
                Text(L("Click to go up")).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(width: g.hole * 1.6)
        .position(g.center)
        .allowsHitTesting(false)
    }

    static func segments(_ focus: DiskUsage.Node) -> [Segment] {
        var out: [Segment] = []
        func add(_ node: DiskUsage.Node, depth: Int, start: Double, span: Double, top: Int?) {
            guard depth <= rings, node.size > 0 else { return }
            var at = start
            for (i, child) in node.children.enumerated() {
                let angle = span * Double(child.size) / Double(node.size)
                defer { at += angle }
                guard angle >= thinnest else { continue }
                let t = top ?? i
                out.append(Segment(node: child, depth: depth, start: at, end: at + angle, top: t))
                if child.isFolder { add(child, depth: depth + 1, start: at, span: angle, top: t) }
            }
        }
        add(focus, depth: 1, start: 0, span: 2 * .pi, top: nil)
        return out
    }

    static func hit(_ point: CGPoint, _ g: Geometry, _ segments: [Segment]) -> DiskUsage.Node? {
        let dx = point.x - g.center.x, dy = point.y - g.center.y
        let r = hypot(dx, dy)
        guard r >= g.hole else { return nil }
        let depth = Int((r - g.hole) / g.ring) + 1
        var angle = atan2(Double(dx), Double(-dy))
        if angle < 0 { angle += 2 * .pi }
        return segments.first { $0.depth == depth && angle >= $0.start && angle < $0.end }?.node
    }

    /// Blue, teal, green, yellow, orange, pink, purple, indigo.
    static let hues: [Double] = [0.58, 0.48, 0.38, 0.13, 0.07, 0.95, 0.78, 0.67]

    /// Each of the middle folder's children has a hue; deeper rings are paler, files paler still.
    static func color(_ node: DiskUsage.Node, top: Int, depth: Int, hovered: Bool = false) -> Color {
        if node.isOther { return Color(white: hovered ? 0.74 : 0.86) }
        let hue = hues[top % hues.count]
        let d = Double(depth - 1)
        let saturation = (node.isFolder ? 0.62 : 0.3) * (1 - 0.16 * d)
        return Color(hue: hue, saturation: saturation, brightness: min(0.9 + 0.025 * d, 0.98) - (hovered ? 0.14 : 0))
    }
}
