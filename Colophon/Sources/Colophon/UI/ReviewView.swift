import SwiftUI

enum ReviewSettings {
    /// The design score at which a cover is called ready to export.
    static let target = 90.0
    /// The low end of the progress track.
    static let trackFloor = 50.0
}

/// Another template built around this book, offered as a different direction.
struct ReviewAlternative: Identifiable {
    let template: CoverTemplate
    let score: Double
    let thumb: CGImage?
    var id: String { template.id }

    /// The strongest few directions for this book. Slow (renders and judges each): call off the main thread.
    static func find(for doc: CoverDocument, keep: Int = 3) -> [ReviewAlternative] {
        let candidates = TemplateRecommender.candidates(for: doc, limit: 10)
        return TemplateRecommender.rank(for: doc, candidates: candidates, keep: keep).map { pick in
            let built = TemplateLibrary.shared.apply(pick.template, to: doc)
            let thumb = ShelfTest.thumbnail(built, cell: CGSize(width: 120, height: 192))
            return ReviewAlternative(template: pick.template, score: min(100, pick.score), thumb: thumb)
        }
    }
}

/// The art director's view of a cover: the shelf on the left, the cover in the middle with a
/// before/after preview of the proposed fixes, and numbered notes on the right. One main action
/// applies the fixes; everything else is quiet.
struct ReviewView: View {
    @Environment(EditorModel.self) private var model
    @State private var proposal: AutoImprover.Outcome?
    @State private var proposalImage: CGImage?
    @State private var thinking = false
    @State private var shelf: ShelfTest.Result?
    @State private var alternatives: [ReviewAlternative] = []
    @State private var split: CGFloat = 0.5
    @State private var appliedFrom: Int?
    @State private var appliedTo: Int?

    var body: some View {
        HStack(spacing: 0) {
            shelfColumn
                .frame(width: 290)
            Divider()
            coverColumn
            Divider()
            notesColumn
                .frame(width: 420)
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button { model.screen = model.variations.isEmpty ? .start : .variations } label: {
                    Label("Ideas", systemImage: "square.grid.2x2")
                }
                .help(model.variations.isEmpty ? "Back to the brief" : "Back to the cover ideas")
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button { model.reviewMode = false } label: { Label("Edit by Hand", systemImage: "pencil") }
                    .help("Open the full editor: layers, type, color and every tool")
                Button { model.showExport = true } label: { Label("Export", systemImage: "square.and.arrow.up") }
                    .help("Export store-ready files for Kindle, Google Play, Apple Books and more")
            }
        }
        .onAppear {
            model.scheduleRender()
            model.scheduleInsights()
        }
        .task(id: model.revision) { await refresh() }
    }

    // MARK: Data

    private var score: Double? { model.critique?.score }

    private var notes: [CriticIssue] {
        let all = (model.critique?.issues ?? []).filter { $0.penalty > 0 }
        return Array(all.sorted { $0.penalty > $1.penalty }.prefix(5))
    }

    private var proposedScore: Double? {
        guard proposalImage != nil, let p = proposal else { return nil }
        return p.report.score
    }

    private func refresh() async {
        let doc = model.document
        let height = model.previewHeight
        let target = ReviewSettings.target
        proposal = nil
        proposalImage = nil
        thinking = true
        try? await Task.sleep(nanoseconds: 500_000_000)
        if Task.isCancelled { return }
        let found = await Task.detached(priority: .userInitiated) { () -> (AutoImprover.Outcome, CGImage?) in
            let outcome = AutoImprover.run(doc, target: target)
            let gained = outcome.report.score - outcome.start.score >= AutoImprover.minimumGain
            let size = CGSize(width: (height / CGFloat(outcome.document.canvas.aspect)).rounded(), height: height)
            let image = gained ? CoverRenderer.shared.render(outcome.document, size: size, quality: .preview) : nil
            return (outcome, image)
        }.value
        if Task.isCancelled { return }
        proposal = found.0
        proposalImage = found.1
        thinking = false
        let shelfResult = await Task.detached(priority: .utility) { ShelfTest.run(doc, columns: 3, rows: 3) }.value
        if Task.isCancelled { return }
        shelf = shelfResult
        let others = await Task.detached(priority: .utility) { ReviewAlternative.find(for: doc) }.value
        if Task.isCancelled { return }
        alternatives = others
    }

    private func applyFixes() {
        guard let p = proposal, proposalImage != nil else { return }
        appliedFrom = Int(p.start.score.rounded())
        appliedTo = Int(p.report.score.rounded())
        model.applyReviewProposal(p.document, report: p.report)
    }

    // MARK: Shelf

    private var shelfColumn: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("The shelf")
                .font(.system(size: 20, design: .serif))
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(Color(white: 0.97))
                if let s = shelf {
                    Image(decorative: s.grid, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .padding(8)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .aspectRatio(0.62, contentMode: .fit)
            if let s = shelf {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Standout \(Int(s.standout.rounded()))")
                        .font(.system(size: 13, weight: .medium))
                    if let first = s.notes.first {
                        Text(first)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Toggle("Show where readers look first", isOn: Binding(
                get: { model.showAttention },
                set: { on in model.showAttention = on; model.scheduleInsights() }))
                .toggleStyle(.checkbox)
                .font(.system(size: 12))
            Spacer(minLength: 0)
        }
        .padding(20)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.panel)
    }

    // MARK: Cover

    private var coverColumn: some View {
        GeometryReader { geo in
            let aspect = CGFloat(model.document.canvas.aspect)
            let h = max(120, min(geo.size.height - 96, (geo.size.width - 110) * aspect))
            let w = h / aspect
            VStack(spacing: 12) {
                coverStack(w: w, h: h)
                HStack {
                    if proposalImage != nil {
                        Text("Now")
                        Spacer()
                        Text("With the fixes · \(Int((proposedScore ?? 0).rounded()))")
                    } else if thinking {
                        Text("Looking for improvements…")
                    }
                }
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(width: w, height: 16)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.canvasBackdrop)
    }

    private func coverStack(w: CGFloat, h: CGFloat) -> some View {
        let showSplit = proposalImage != nil
        return ZStack(alignment: .leading) {
            if let after = proposalImage {
                Image(decorative: after, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: w, height: h)
            }
            if let now = model.preview {
                Image(decorative: now, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: w, height: h)
                    .mask(alignment: .leading) {
                        Rectangle().frame(width: showSplit ? w * split : w)
                    }
            }
            if model.showAttention, let heat = model.attentionMap {
                Image(decorative: heat, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: w, height: h)
                    .opacity(0.55)
                    .allowsHitTesting(false)
            }
            if showSplit {
                Rectangle()
                    .fill(Color.white)
                    .frame(width: 2, height: h + 16)
                    .shadow(color: .black.opacity(0.35), radius: 2)
                    .offset(x: w * split - 1)
                Circle()
                    .fill(Color.white)
                    .frame(width: 30, height: 30)
                    .shadow(color: .black.opacity(0.3), radius: 4, y: 1)
                    .overlay {
                        Image(systemName: "chevron.left.chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color.black.opacity(0.7))
                    }
                    .offset(x: w * split - 15, y: h * 0.26)
            }
        }
        .frame(width: w, height: h)
        .background(Color.black.opacity(0.08))
        .shadow(color: .black.opacity(0.3), radius: 18, y: 8)
        .overlay { markers(h: h) }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { v in
            guard showSplit else { return }
            split = min(0.97, max(0.03, v.location.x / w))
        })
        .help(showSplit ? "Drag to compare the cover now with the proposed fixes" : "")
    }

    private func markers(h: CGFloat) -> some View {
        ZStack {
            ForEach(Array(notes.enumerated()), id: \.element.id) { i, issue in
                if let id = issue.layerID, let layer = model.document.layer(id) {
                    numberBadge(i + 1)
                        .position(x: -22, y: CGFloat(layer.frame.y + layer.frame.h / 2) * h)
                }
            }
        }
    }

    private func numberBadge(_ n: Int) -> some View {
        Text("\(n)")
            .font(.system(size: 11, weight: .semibold).monospacedDigit())
            .frame(width: 20, height: 20)
            .background(Circle().fill(Theme.panel))
            .overlay(Circle().strokeBorder(Color.primary.opacity(0.7), lineWidth: 1.2))
    }

    // MARK: Notes

    private var notesColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            track
                .padding(.top, 22)
            Text("Notes from the art director")
                .font(.system(size: 20, design: .serif))
                .padding(.top, 30)
                .padding(.bottom, 8)
            if notes.isEmpty {
                Text(model.critique == nil ? "Reading the cover…" : "Nothing to fix. This cover is ready.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .padding(.top, 6)
            }
            ForEach(Array(notes.enumerated()), id: \.element.id) { i, issue in
                noteRow(i + 1, issue)
            }
            if let from = appliedFrom, let to = appliedTo {
                Divider().padding(.vertical, 10)
                HStack(spacing: 10) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text("Fixes applied · \(from) → \(to)")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Undo") {
                        model.undo()
                        appliedFrom = nil
                        appliedTo = nil
                    }
                    .disabled(!model.canUndo)
                }
            }
            Spacer(minLength: 16)
            directions
        }
        .padding(24)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.panel)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(score.map { "\(Int($0.rounded()))" } ?? "–")
                .font(.system(size: 52, weight: .light, design: .serif))
            if let p = proposedScore {
                Text("→ \(Int(p.rounded())) with the fixes")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
            } else if thinking {
                Text("Looking for improvements…")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button { applyFixes() } label: {
                Text("Apply Fixes")
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(proposalImage == nil)
            .help(proposalImage == nil ? "No edit found that raises the score" : "Apply the proposed fixes shown on the right half of the cover")
        }
    }

    private func trackX(_ s: Double, _ width: CGFloat) -> CGFloat {
        let floor = ReviewSettings.trackFloor
        return CGFloat((min(100, max(floor, s)) - floor) / (100 - floor)) * width
    }

    private var track: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { g in
                let width = g.size.width
                let now = score ?? ReviewSettings.trackFloor
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.14)).frame(height: 2)
                    Capsule().fill(Color.primary).frame(width: trackX(now, width), height: 2)
                    Circle().fill(Color.primary).frame(width: 8, height: 8)
                        .offset(x: trackX(now, width) - 4)
                    Rectangle().fill(Color.primary.opacity(0.6)).frame(width: 1.5, height: 11)
                        .offset(x: trackX(ReviewSettings.target, width))
                }
                .frame(height: 12)
            }
            .frame(height: 12)
            HStack {
                Text(notes.isEmpty ? "No notes open" : notes.count == 1 ? "1 note open" : "\(notes.count) notes open")
                Spacer()
                Text("Ready to export at \(Int(ReviewSettings.target))")
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            Text("You can export at any score")
                .font(.system(size: 12))
                .foregroundStyle(.tertiary)
        }
    }

    private func noteRow(_ n: Int, _ issue: CriticIssue) -> some View {
        HStack(alignment: .top, spacing: 10) {
            numberBadge(n)
            VStack(alignment: .leading, spacing: 4) {
                Text(issue.message)
                    .font(.system(size: 13))
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Circle()
                        .fill(issue.severity == .fail ? Theme.accent : issue.severity == .warning ? Color.orange : Color.secondary)
                        .frame(width: 6, height: 6)
                    Text("Worth +\(max(1, Int(issue.penalty.rounded())))")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            if let id = issue.layerID {
                Button("Fix by Hand") {
                    model.selection = id
                    model.reviewMode = false
                }
                .controlSize(.small)
                .help("Open the editor with this line selected")
            }
        }
        .padding(.vertical, 9)
    }

    private var directions: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Or try another direction")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Text("Your cover is kept in Versions")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
            HStack(alignment: .top, spacing: 14) {
                if alternatives.isEmpty {
                    Text("Designing alternatives…")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(height: 84)
                }
                ForEach(alternatives) { alt in
                    Button {
                        model.snapshot(reason: "Before \(alt.template.name)")
                        model.applyTemplate(alt.template)
                    } label: {
                        HStack(spacing: 8) {
                            if let t = alt.thumb {
                                Image(decorative: t, scale: 1)
                                    .resizable()
                                    .interpolation(.high)
                                    .aspectRatio(contentMode: .fit)
                                    .frame(height: 84)
                                    .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(alt.template.name)
                                    .font(.system(size: 12))
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                Text("\(Int(alt.score.rounded()))")
                                    .font(.system(size: 12).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Rebuild the cover in this direction (undoable)")
                }
                Spacer(minLength: 0)
            }
        }
    }
}
