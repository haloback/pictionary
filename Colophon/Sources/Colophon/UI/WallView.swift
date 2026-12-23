import SwiftUI

/// Sizes for a favorite two rows tall with eight covers around it, fitted to the space.
struct WallMetrics {
    static let gap: CGFloat = 22
    static let caption: CGFloat = 38
    static let favoriteCaption: CGFloat = 106

    let small: CGFloat
    let large: CGFloat

    init(space: CGSize, aspect: CGFloat) {
        let a = max(0.2, aspect)
        let s = (space.height - WallMetrics.gap - 2 * WallMetrics.caption) / (2 * a)
        let l = (space.height - WallMetrics.favoriteCaption) / a
        let k = min(1, (space.width - 4 * WallMetrics.gap) / max(1, 4 * s + l))
        small = max(60, s * k)
        large = max(120, l * k)
    }

    var totalWidth: CGFloat { 4 * small + large + 4 * WallMetrics.gap }
}

/// Finding a cover: the favorite large, eight others around it, and each new round drawn from what was
/// kept and locked. Earlier rounds wait on the left.
struct WallView: View {
    @Environment(EditorModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                RoundsRail().frame(width: 156)
                Rectangle().fill(StudioTheme.rule).frame(width: 1)
                WallGrid().padding(24)
            }
            NextRoundStrip()
        }
        .background(StudioTheme.ground)
        .foregroundStyle(StudioTheme.ink)
        .tint(StudioTheme.lime)
        .environment(\.colorScheme, .dark)
        .toolbar { toolbar }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button { model.screen = .start } label: { Label("Brief", systemImage: "chevron.left") }
                .help("Back to the brief: title, author, genre and pictures")
        }
        ToolbarItem(placement: .principal) {
            VStack(spacing: 0) {
                Text(model.document.book.title.isEmpty ? "Cover ideas" : model.document.book.title).font(.headline)
                Text(model.document.book.genre.label).font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button { model.generateVariations() } label: { Label("Start Fresh", systemImage: "arrow.triangle.2.circlepath") }
                .help("A round of nine unrelated ideas from the brief")
            Button { if let f = model.round?.favorite { model.adopt(f, face: .hand) } } label: { Label("Edit by Hand", systemImage: "pencil") }
                .help("Open the large cover in the full editor")
                .disabled(model.round?.favorite == nil)
            Button {
                if let f = model.round?.favorite {
                    model.adopt(f)
                    model.showExport = true
                }
            } label: { Label("Export", systemImage: "square.and.arrow.up") }
                .help("Export the large cover for the stores")
                .disabled(model.round?.favorite == nil)
        }
    }
}

// MARK: Rounds

private struct RoundsRail: View {
    @Environment(EditorModel.self) private var model

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    ForEach(Array(model.rounds.enumerated()), id: \.element.id) { i, round in
                        if i == model.roundIndex { current(i) } else { earlier(i, round) }
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: model.rounds.count) { _, _ in
                if let last = model.rounds.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
        .background(StudioTheme.panel)
    }

    private func current(_ i: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Round \(i + 1)").font(.system(size: 14, weight: .semibold))
            Text(model.rounds.count > 1 ? "On the wall now. Go back to any round, nothing is lost." : "On the wall now. Every round you make stays here.")
                .font(.system(size: 12))
                .foregroundStyle(StudioTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func earlier(_ i: Int, _ round: CoverRound) -> some View {
        let aspect = CGFloat(model.document.canvas.aspect)
        let shown = Array(([round.favorite].compactMap { $0 } + round.others).prefix(4))
        return Button { model.showRound(i) } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Round \(i + 1)").font(.system(size: 14, weight: .semibold)).foregroundStyle(StudioTheme.ink)
                    Spacer()
                    Text("Show").font(.system(size: 12)).underline().foregroundStyle(StudioTheme.ink2)
                }
                LazyVGrid(columns: [GridItem(.fixed(56), spacing: 8), GridItem(.fixed(56))], alignment: .leading, spacing: 8) {
                    ForEach(shown) { v in CoverImage(image: v.thumbnail, width: 56, aspect: aspect) }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Put round \(i + 1) back on the wall")
        .accessibilityLabel("Show round \(i + 1)")
    }
}

// MARK: The wall

private struct WallGrid: View {
    @Environment(EditorModel.self) private var model

    var body: some View {
        GeometryReader { geo in
            let aspect = CGFloat(model.document.canvas.aspect)
            let m = WallMetrics(space: geo.size, aspect: aspect)
            if let round = model.round {
                wall(round, m, aspect)
                    .frame(width: geo.size.width, height: geo.size.height)
            } else {
                empty.frame(width: geo.size.width, height: geo.size.height)
            }
        }
    }

    private var empty: some View {
        VStack(spacing: 14) {
            Text("No covers on the wall yet").font(.system(size: 18, weight: .medium))
            Text("Start with nine ideas drawn from your brief.").foregroundStyle(StudioTheme.ink2)
            Button("Design nine covers") { model.generateVariations() }.buttonStyle(StudioPrimaryButton())
        }
    }

    private func wall(_ round: CoverRound, _ m: WallMetrics, _ aspect: CGFloat) -> some View {
        let others = round.others
        return HStack(alignment: .top, spacing: WallMetrics.gap) {
            column(others, [0, 4], m, aspect)
            FavoriteCover(variation: round.favorite, width: m.large, aspect: aspect)
            column(others, [1, 5], m, aspect)
            column(others, [2, 6], m, aspect)
            column(others, [3, 7], m, aspect)
        }
    }

    private func column(_ covers: [Variation], _ slots: [Int], _ m: WallMetrics, _ aspect: CGFloat) -> some View {
        VStack(spacing: WallMetrics.gap) {
            ForEach(slots, id: \.self) { i in
                if i < covers.count {
                    WallCover(variation: covers[i], width: m.small, aspect: aspect)
                } else {
                    VStack(spacing: 0) {
                        Rectangle().fill(StudioTheme.slot)
                            .frame(width: m.small, height: m.small * aspect)
                            .overlay { if model.round?.isFilling == true { ProgressView().controlSize(.small) } }
                        Color.clear.frame(width: m.small, height: WallMetrics.caption)
                    }
                }
            }
        }
    }
}

private struct WallCover: View {
    @Environment(EditorModel.self) private var model
    let variation: Variation
    let width: CGFloat
    let aspect: CGFloat
    @State private var hover = false

    var body: some View {
        VStack(spacing: 0) {
            Button { model.setFavorite(variation.id) } label: {
                CoverImage(image: variation.thumbnail, width: width, aspect: aspect)
                    .overlay { if hover { Rectangle().strokeBorder(StudioTheme.ink, lineWidth: 2).padding(-5) } }
            }
            .buttonStyle(.plain)
            .help("See it large and make it the favorite")
            .accessibilityLabel("See \(variation.label) large")
            HStack(spacing: 6) {
                Text(hover ? "See it large" : variation.label)
                    .font(.system(size: 12))
                    .foregroundStyle(hover ? StudioTheme.ink : StudioTheme.ink2)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button { model.toggleFavorite(variation.id) } label: {
                    HStack(spacing: 4) {
                        if variation.favorite { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)) }
                        Text(variation.favorite ? "Kept" : "Keep")
                    }
                }
                .buttonStyle(StudioQuietButton(selected: variation.favorite, compact: true))
                .fixedSize()
                .help(variation.favorite ? "Leave it out of the next round" : "Draw on this cover in the next round")
            }
            .frame(width: width, height: WallMetrics.caption, alignment: .bottom)
        }
        .onHover { hover = $0 }
        .contextMenu {
            Button("Refine This Cover") { model.adopt(variation) }
            Button("See It Large") { model.setFavorite(variation.id) }
            Button(variation.favorite ? "Don't Keep" : "Keep") { model.toggleFavorite(variation.id) }
        }
    }
}

private struct FavoriteCover: View {
    @Environment(EditorModel.self) private var model
    let variation: Variation?
    let width: CGFloat
    let aspect: CGFloat
    @State private var sharp: CGImage?
    @State private var sharpID: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { if let v = variation { model.adopt(v) } } label: {
                CoverImage(image: sharpID == variation?.id ? sharp ?? variation?.thumbnail : variation?.thumbnail, width: width, aspect: aspect)
            }
            .buttonStyle(.plain)
            .disabled(variation == nil)
            .help("Refine this cover")
            .accessibilityLabel("Refine \(variation?.label ?? "the favorite")")
            caption
                .frame(width: width, height: WallMetrics.favoriteCaption, alignment: .bottom)
        }
        .task(id: variation?.id) { await sharpen() }
    }

    private func sharpen() async {
        guard let v = variation else { return }
        let doc = v.document
        let img = await Task.detached(priority: .userInitiated) {
            CoverRenderer.shared.render(doc, size: CGSize(width: 960, height: (960 * doc.canvas.aspect).rounded()), quality: .preview)
        }.value
        if Task.isCancelled { return }
        sharp = img
        sharpID = v.id
    }

    private var caption: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Text(variation?.label ?? "Designing nine covers…")
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let v = variation {
                    Button("Refine this cover") { model.adopt(v) }
                        .buttonStyle(StudioQuietButton(compact: true))
                        .fixedSize()
                        .help("Open it in the studio")
                }
            }
            if let v = variation { LockBar(document: v.document) }
        }
    }
}

/// Lock what you like about the favorite; the next round keeps it.
private struct LockBar: View {
    @Environment(EditorModel.self) private var model
    let document: CoverDocument

    private static let all: [RandomAspect] = [.layout, .colors, .fonts, .titleStyle, .photoLook]

    static func label(_ a: RandomAspect) -> String {
        switch a {
        case .titleStyle: return "Title style"
        case .photoLook: return "Photo look"
        default: return a.label
        }
    }

    var body: some View {
        let can = CoverRounds.lockable(for: document)
        HStack(spacing: 0) {
            ForEach(LockBar.all.filter { can.contains($0) }) { a in segment(a) }
        }
        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(StudioTheme.rule2))
        .help("Lock what you like about this cover. The next round keeps it.")
    }

    private func segment(_ a: RandomAspect) -> some View {
        let on = model.wallLocks.contains(a)
        return Button {
            if on { model.wallLocks.remove(a) } else { model.wallLocks.insert(a) }
        } label: {
            VStack(spacing: 3) {
                Image(systemName: on ? "lock.fill" : "lock.open").font(.system(size: 11))
                Text(LockBar.label(a)).font(.system(size: 11, weight: on ? .semibold : .regular)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(on ? StudioTheme.ink : StudioTheme.ink2)
            .padding(.horizontal, 3)
            .frame(maxWidth: .infinity, minHeight: 42)
            .background(on ? StudioTheme.slot : Color.clear, in: RoundedRectangle(cornerRadius: 5))
            .overlay { if on { RoundedRectangle(cornerRadius: 5).strokeBorder(StudioTheme.lime, lineWidth: 1.5) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Lock \(LockBar.label(a))")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: The next round

private struct NextRoundStrip: View {
    @Environment(EditorModel.self) private var model

    private var favorite: Variation? { model.round?.favorite }
    private var kept: [Variation] { model.round?.kept ?? [] }
    private var allLocked: Bool {
        guard let f = favorite else { return false }
        return CoverRounds.open(for: f.document, locks: model.wallLocks).isEmpty
    }
    private var number: Int { model.rounds.count + (model.isGenerating ? 0 : 1) }

    private var message: String {
        if model.isGenerating { return "Designing round \(number). Covers appear as they're ready." }
        if allLocked { return "Everything is locked, so nothing could change. Unlock at least one thing." }
        let source = kept.isEmpty ? "New covers drawn from your favorite. Keep others you like to mix them in."
                                  : "New covers drawn from your favorite and the \(kept.count == 1 ? "one" : "\(kept.count)") you kept."
        return model.wallLocks.isEmpty ? source : source + " Whatever is locked stays the same."
    }

    var body: some View {
        HStack(spacing: 18) {
            Text("Round \(number)").font(.system(size: 14, weight: .semibold)).fixedSize()
            thumbs
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(StudioTheme.ink2)
                .lineLimit(3)
                .frame(maxWidth: 420, alignment: .leading)
            Spacer(minLength: 0)
            Button(model.isGenerating ? "Designing…" : "Make round \(number)") { model.makeNextRound() }
                .buttonStyle(StudioPrimaryButton())
                .fixedSize()
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(model.isGenerating || favorite == nil || allLocked)
                .help("Design eight new covers around your favorite (⌘Return)")
        }
        .padding(.horizontal, 24)
        .frame(height: 88)
        .background(StudioTheme.panel)
        .overlay(alignment: .top) { Rectangle().fill(StudioTheme.rule).frame(height: 1) }
    }

    @ViewBuilder
    private var thumbs: some View {
        let aspect = CGFloat(model.document.canvas.aspect)
        let w = min(38, 60 / aspect)
        HStack(spacing: 8) {
            if let f = favorite, !model.isGenerating {
                CoverImage(image: f.thumbnail, width: w, aspect: aspect)
                    .overlay { Rectangle().strokeBorder(StudioTheme.ink, lineWidth: 1.5).padding(-3) }
                ForEach(kept.prefix(4)) { v in CoverImage(image: v.thumbnail, width: w, aspect: aspect) }
                if kept.count > 4 { Text("+\(kept.count - 4)").font(.system(size: 12)).foregroundStyle(StudioTheme.ink2) }
            }
        }
        .accessibilityHidden(true)
    }
}
