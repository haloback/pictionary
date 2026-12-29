import SwiftUI

/// Refining one cover: the cover fills a dark room, a click on any part brings up just that part's
/// controls, and the art director offers one suggestion at a time.
struct StudioView: View {
    @Environment(EditorModel.self) private var model
    @State private var showVersions = false

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                let l = StudioLayout(space: geo.size, aspect: CGFloat(model.document.canvas.aspect))
                ZStack(alignment: .topLeading) {
                    StudioCanvas(rect: l.cover)
                    if let f = model.selectedLayer?.frame {
                        LeaderLine(from: f.pixels(in: l.cover.size).offsetBy(dx: l.cover.minX, dy: l.cover.minY), to: l.panel)
                    }
                    AdvicePanel()
                        .frame(width: l.advice.width, height: l.advice.height, alignment: .leading)
                        .offset(x: l.advice.minX, y: l.advice.minY)
                    PartPanel(maxHeight: l.panel.height)
                        .frame(width: l.panel.width, height: l.panel.height, alignment: .top)
                        .offset(x: l.panel.minX, y: l.panel.minY)
                }
            }
            if showVersions { VersionsStrip() }
            StudioBar(showVersions: $showVersions)
        }
        .background(StudioTheme.ground)
        .foregroundStyle(StudioTheme.ink)
        .tint(StudioTheme.lime)
        .environment(\.colorScheme, .dark)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button { model.backToWall() } label: { Label("The Wall", systemImage: "chevron.left") }
                    .help("Back to the wall. Your changes come with you.")
            }
            ToolbarItem(placement: .principal) {
                Text(model.document.book.title.isEmpty ? "Your cover" : model.document.book.title).font(.headline)
            }
            ToolbarItem(placement: .primaryAction) {
                Button { model.editorFace = .hand } label: { Label("Edit by Hand", systemImage: "pencil") }
                    .help("Open the full editor: layers, effects and every tool")
            }
        }
        .onAppear {
            model.tool = .select
            model.scheduleRender()
            model.scheduleInsights()
        }
    }
}

/// Where the cover and the two side panels go.
struct StudioLayout {
    static let side: CGFloat = 300
    let cover: CGRect
    let panel: CGRect
    let advice: CGRect

    init(space: CGSize, aspect: CGFloat) {
        let pad: CGFloat = 24, gap: CGFloat = 40
        let maxW = max(80, space.width - 2 * (StudioLayout.side + pad + gap))
        let h = max(80, min(space.height - 2 * pad, maxW * aspect))
        let w = h / aspect
        cover = CGRect(x: (space.width - w) / 2, y: (space.height - h) / 2, width: w, height: h)
        // The panels stay near the cover on wide windows instead of drifting to the edges.
        let s = StudioLayout.side
        let px = min(space.width - pad - s, cover.maxX + 72)
        let ax = max(pad, cover.minX - 72 - s)
        panel = CGRect(x: px, y: pad, width: s, height: max(80, space.height - 2 * pad))
        advice = CGRect(x: ax, y: pad, width: s, height: max(80, space.height - 2 * pad))
    }
}

/// Ties the selected part to its panel.
private struct LeaderLine: View {
    let from: CGRect
    let to: CGRect

    var body: some View {
        Path { p in
            let end = CGPoint(x: to.minX, y: to.minY + 30)
            let y = min(max(end.y, from.minY + 8), from.maxY - 8)
            let bend = to.minX - 16
            p.move(to: CGPoint(x: min(from.maxX, bend), y: y))
            p.addLine(to: CGPoint(x: bend, y: y))
            p.addLine(to: CGPoint(x: bend, y: end.y))
            p.addLine(to: end)
        }
        .stroke(StudioTheme.lime, lineWidth: 1)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: The cover

private struct StudioCanvas: View {
    @Environment(EditorModel.self) private var model
    let rect: CGRect
    @State private var dragging: (id: UUID, start: NRect)?
    @State private var hoverID: UUID?
    @FocusState private var focused: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            StudioTheme.ground
            cover
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)
            Canvas { ctx, _ in draw(ctx) }.allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            if case .active(let p) = phase { hoverID = hit(p) } else { hoverID = nil }
        }
        .gesture(drag)
        .simultaneousGesture(SpatialTapGesture().onEnded { v in
            focused = true
            model.selection = hit(v.location)
        })
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow], phases: [.down, .repeat]) { press in
            guard model.selection != nil else { return .ignored }
            let step = press.modifiers.contains(.shift) ? 0.02 : 0.002
            switch press.key {
            case .leftArrow: model.nudge(dx: -step, dy: 0)
            case .rightArrow: model.nudge(dx: step, dy: 0)
            case .upArrow: model.nudge(dx: 0, dy: -step)
            default: model.nudge(dx: 0, dy: step)
            }
            return .handled
        }
        .onKeyPress(.escape) {
            model.selection = nil
            return .handled
        }
        .onChange(of: rect.height, initial: true) { _, h in
            let target = (h * 2).clamped(900, 2200)
            if abs(target - model.previewHeight) / model.previewHeight > 0.15 {
                model.previewHeight = target
                model.scheduleRender()
            }
        }
        .accessibilityLabel("The cover")
    }

    @ViewBuilder
    private var cover: some View {
        if let img = model.preview {
            Image(decorative: img, scale: 1).resizable().interpolation(.high)
        } else {
            Rectangle().fill(StudioTheme.slot).overlay(ProgressView())
        }
    }

    private func hit(_ p: CGPoint) -> UUID? {
        CanvasHit.layer(at: Double((p.x - rect.minX) / rect.width), Double((p.y - rect.minY) / rect.height), in: model.document)
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 3)
            .onChanged { v in
                if dragging == nil {
                    guard let id = hit(v.startLocation), let l = model.document.layer(id), !l.isLocked, l.frame.area < 0.85 else { return }
                    model.selection = id
                    dragging = (id, l.frame)
                }
                guard let d = dragging else { return }
                var f = d.start
                f.x += Double(v.translation.width / rect.width)
                f.y += Double(v.translation.height / rect.height)
                let moved = f
                model.mutate(undoKey: "drag-\(d.id)") { doc in
                    if let i = doc.index(of: d.id) { doc.layers[i].frame = moved }
                }
            }
            .onEnded { _ in dragging = nil }
    }

    private func draw(_ ctx: GraphicsContext) {
        if let h = hoverID, h != model.selection, let l = model.document.layer(h) {
            outline(ctx, l, ticks: false)
        }
        if let l = model.selectedLayer { outline(ctx, l, ticks: true) }
    }

    /// A thin frame with lime corners, edged in black so it shows on pale covers too.
    private func outline(_ ctx: GraphicsContext, _ l: Layer, ticks: Bool) {
        let f = l.frame.pixels(in: rect.size).offsetBy(dx: rect.minX, dy: rect.minY)
        var c = ctx
        if l.rotation != 0 {
            c.translateBy(x: f.midX, y: f.midY)
            c.rotate(by: .degrees(l.rotation))
            c.translateBy(x: -f.midX, y: -f.midY)
        }
        c.stroke(Path(f), with: .color(.black.opacity(0.55)), lineWidth: 2.5)
        c.stroke(Path(f), with: .color(.white.opacity(0.9)), lineWidth: 1)
        guard ticks else { return }
        let t = min(16, f.width / 3, f.height / 3)
        var p = Path()
        for (x, dx) in [(f.minX, t), (f.maxX, -t)] {
            for (y, dy) in [(f.minY, t), (f.maxY, -t)] {
                p.move(to: CGPoint(x: x + dx, y: y))
                p.addLine(to: CGPoint(x: x, y: y))
                p.addLine(to: CGPoint(x: x, y: y + dy))
            }
        }
        c.stroke(p, with: .color(.black), style: StrokeStyle(lineWidth: 6, lineCap: .square))
        c.stroke(p, with: .color(StudioTheme.lime), style: StrokeStyle(lineWidth: 3.5, lineCap: .square))
    }
}

// MARK: The art director

private struct AdvicePanel: View {
    @Environment(EditorModel.self) private var model
    @State private var advice: StudioAdvice?
    @State private var before: CGImage?
    @State private var after: CGImage?
    @State private var thinking = true
    @State private var left: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let a = advice, a.headline != left {
                suggestion(a)
            } else {
                quiet
            }
        }
        .task(id: model.revision) { await refresh() }
    }

    private func refresh() async {
        let doc = model.document
        advice = nil
        thinking = true
        try? await Task.sleep(nanoseconds: 700_000_000)
        if Task.isCancelled { return }
        let found = await Heavy.run(.utility, stoppable: { stop -> (StudioAdvice, CGImage?, CGImage?)? in
            guard let a = StudioAdvice.find(for: doc, stop: stop), !stop() else { return nil }
            return (a, AdvicePanel.picture(doc, a.focus), AdvicePanel.picture(a.document, a.focus))
        })
        if Task.isCancelled { return }
        advice = found?.0
        before = found?.1
        after = found?.2
        thinking = false
    }

    /// The whole cover, or a close look at the part that changes.
    nonisolated private static func picture(_ doc: CoverDocument, _ focus: NRect?) -> CGImage? {
        let w = 600.0, h = (600 * doc.canvas.aspect).rounded()
        guard let full = CoverRenderer.shared.render(doc, size: CGSize(width: w, height: h), quality: .preview) else { return nil }
        guard let f = focus?.insetBy(dx: -0.05, dy: -0.04) else { return full }
        let crop = f.pixels(in: CGSize(width: w, height: h)).intersection(CGRect(x: 0, y: 0, width: w, height: h)).integral
        return crop.isEmpty ? full : full.cropping(to: crop) ?? full
    }

    @ViewBuilder
    private func suggestion(_ a: StudioAdvice) -> some View {
        Text(a.headline)
            .font(.system(size: 21, weight: .regular))
            .fixedSize(horizontal: false, vertical: true)
        Text(a.reason)
            .font(.system(size: 13))
            .foregroundStyle(StudioTheme.ink2)
            .fixedSize(horizontal: false, vertical: true)
        HStack(alignment: .top, spacing: 12) {
            picture(before, "Now")
            picture(after, "With the change")
        }
        if !a.changes.isEmpty {
            Text("Changes " + a.changes.formatted(.list(type: .and)) + ".")
                .font(.system(size: 12))
                .foregroundStyle(StudioTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        HStack(spacing: 10) {
            Button("Make the change") {
                left = nil
                model.applyReviewProposal(a.document, report: a.report)
            }
            .buttonStyle(StudioPrimaryButton())
            Button("Leave it") { left = a.headline }
                .buttonStyle(StudioQuietButton())
        }
        .padding(.top, 2)
        Text("The score goes from \(a.fromScore) to \(a.toScore). You can undo it.")
            .font(.system(size: 12).monospacedDigit())
            .foregroundStyle(StudioTheme.ink2)
    }

    private func picture(_ img: CGImage?, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 4).fill(StudioTheme.slot)
                if let img {
                    Image(decorative: img, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                }
            }
            .frame(width: 144, height: 170)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            Text(label).font(.system(size: 12)).foregroundStyle(StudioTheme.ink2)
        }
    }

    @ViewBuilder
    private var quiet: some View {
        let notes = (model.critique?.issues ?? []).filter { $0.penalty > 0 }.count
        if thinking {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("The art director is looking…").font(.system(size: 13)).foregroundStyle(StudioTheme.ink2)
            }
        } else if advice != nil {
            Text("Left as it is").font(.system(size: 21))
            Button("Show the suggestion again") { left = nil }.buttonStyle(StudioTextButton())
        } else if notes == 0 {
            Text("The art director has nothing to change").font(.system(size: 21)).fixedSize(horizontal: false, vertical: true)
            Text("This cover is ready to export.").font(.system(size: 13)).foregroundStyle(StudioTheme.ink2)
        } else {
            Text("Nothing here has a quick fix").font(.system(size: 21)).fixedSize(horizontal: false, vertical: true)
            Text(notes == 1 ? "One note needs your own eye." : "\(notes) notes need your own eye.").font(.system(size: 13)).foregroundStyle(StudioTheme.ink2)
            Button("Read the notes") { model.editorFace = .notes }.buttonStyle(StudioQuietButton())
        }
    }
}

// MARK: Bottom bar

private struct StudioBar: View {
    @Environment(EditorModel.self) private var model
    @Binding var showVersions: Bool

    private var notes: Int { (model.critique?.issues ?? []).filter { $0.penalty > 0 }.count }

    private var titleVerdict: String {
        guard let c = model.critique, let id = model.document.textLayer(role: .title)?.id else { return "Checking the title" }
        let bad = c.issues.contains { $0.layerID == id && ($0.kind == .legibility || $0.kind == .patchy || $0.kind == .prominence) }
        return bad ? "The title is hard to read" : "The title still reads"
    }

    var body: some View {
        HStack(spacing: 18) {
            Button { model.editorFace = .notes } label: { score }
                .buttonStyle(.plain)
                .help("Read the art director's notes")
            Rectangle().fill(StudioTheme.rule2).frame(width: 1, height: 32)
            Button { model.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                .buttonStyle(StudioTextButton())
                .disabled(!model.canUndo)
            Button { showVersions.toggle() } label: {
                HStack(spacing: 5) {
                    Text(model.versions.count == 1 ? "1 version" : "\(model.versions.count) versions")
                    Image(systemName: showVersions ? "chevron.down" : "chevron.up").font(.system(size: 9, weight: .semibold))
                }
            }
            .buttonStyle(StudioTextButton())
            .help(showVersions ? "Hide the versions" : "Everything you've tried on this cover")
            Button { model.showColors.toggle() } label: { Label("Colors", systemImage: "paintpalette") }
                .buttonStyle(StudioTextButton())
                .help("Change the mood of the whole cover with one color")
            Spacer(minLength: 0)
            if model.selection == nil && !model.showColors {
                Text("Click any part of the cover to change it").font(.system(size: 12)).foregroundStyle(StudioTheme.ink2).lineLimit(1)
            }
            Spacer(minLength: 0)
            storeSize
            Button("Export") { model.showExport = true }
                .buttonStyle(StudioQuietButton())
                .help("Files for Kindle, Apple Books, Google Play and more")
        }
        .padding(.horizontal, 24)
        .frame(height: 72)
        .background(StudioTheme.panel)
        .overlay(alignment: .top) { Rectangle().fill(StudioTheme.rule).frame(height: 1) }
    }

    private var score: some View {
        HStack(spacing: 10) {
            Text(model.critique.map { "\(Int($0.score.rounded()))" } ?? "–")
                .font(.system(size: 32, weight: .light).monospacedDigit())
            VStack(alignment: .leading, spacing: 2) {
                Text("Cover score").font(.system(size: 12, weight: .medium))
                Text(model.critique == nil ? "Reading the cover" : notes == 0 ? "Nothing to fix" : notes == 1 ? "1 note to look at" : "\(notes) notes to look at")
                    .font(.system(size: 12))
                    .foregroundStyle(StudioTheme.ink2)
            }
        }
        .contentShape(Rectangle())
    }

    private var storeSize: some View {
        HStack(alignment: .center, spacing: 12) {
            if let img = model.preview {
                let h = min(58, 60 * model.document.canvas.aspect)
                Image(decorative: img, scale: 1).resizable().interpolation(.medium)
                    .frame(width: h / model.document.canvas.aspect, height: h)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("At store size").font(.system(size: 12, weight: .medium))
                Text(titleVerdict).font(.system(size: 12)).foregroundStyle(StudioTheme.ink2)
            }
        }
        .fixedSize()
        .help("About how small the cover appears in search results")
    }
}
