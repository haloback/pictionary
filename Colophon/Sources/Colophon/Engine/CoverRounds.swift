import Foundation

/// One round on the wall: a favorite shown large and the covers around it. Earlier rounds stay as they were.
struct CoverRound: Identifiable {
    let id = UUID()
    var covers: [Variation]
    var favoriteID: UUID?
    /// True until the round's new covers have been designed.
    var isFilling = false

    var favorite: Variation? { covers.first { $0.id == favoriteID } ?? covers.first }
    var others: [Variation] { covers.filter { $0.id != favorite?.id } }
    /// Marked "Keep", in wall order, without the favorite.
    var kept: [Variation] { others.filter(\.favorite) }
}

/// Designs the wall's rounds. A first round is nine different ideas; every later one is drawn from the
/// favorite and the covers the author kept, and whatever is locked comes from the favorite unchanged.
enum CoverRounds {
    struct Cover {
        var document: CoverDocument
        var label: String
    }

    static let size = 9

    // MARK: Locks

    /// What can be locked on a cover. The photo's look only counts when there is a photo.
    static func lockable(for doc: CoverDocument) -> [RandomAspect] {
        var out: [RandomAspect] = [.layout, .colors, .fonts, .titleStyle]
        if doc.layers.contains(where: { $0.imageContent != nil }) { out.append(.photoLook) }
        return out
    }

    /// What a new round may still change.
    static func open(for doc: CoverDocument, locks: Set<RandomAspect>) -> [RandomAspect] {
        lockable(for: doc).filter { !locks.contains($0) }
    }

    // MARK: First round

    /// Nine different ideas from the brief, strongest first. Slow (judges every candidate): call off the main thread.
    static func first(base: CoverDocument, only archetype: Archetype? = nil, seed: Int) -> [Cover] {
        var candidates = CoverComposer.variations(base: base, count: archetype == nil ? 14 : size, seed: seed, only: archetype)
        for i in candidates.indices { Critic.airOut(&candidates[i]) }
        var signatures: [CoverDocument] = []
        if archetype == nil {
            var rng = SeededRNG(seed: seed &+ 77)
            var designs = SignatureLibrary.all.filter { $0.genre == base.book.genre }
            for _ in 0..<6 where !designs.isEmpty {
                let d = designs.remove(at: rng.int(designs.count))
                signatures.append(SignatureLibrary.build(d, palette: rng.int(d.palettes.count), base: base))
            }
        }
        // The hand-composed designs lead and hold four of the nine places; the rest are composed for this book.
        let led = Array(ranked(signatures).prefix(4))
        let rest = spread(ranked(candidates), count: size - led.count)
        var mixed: [CoverDocument] = []
        for i in 0..<max(led.count, rest.count) {
            if i < led.count { mixed.append(led[i]) }
            if i < rest.count { mixed.append(rest[i]) }
        }
        return mixed.map { Cover(document: $0, label: name($0)) }
    }

    private static func ranked(_ docs: [CoverDocument]) -> [CoverDocument] {
        let judged = docs.enumerated().map { (index: $0.offset, doc: $0.element, score: Critic.review($0.element).score) }
        return judged.sorted { $0.score == $1.score ? $0.index < $1.index : $0.score > $1.score }.map(\.doc)
    }

    /// The design's name without its collection.
    static func name(_ doc: CoverDocument) -> String {
        doc.archetypeName.replacingOccurrences(of: "Signature: ", with: "")
    }

    /// The best `count`, taking one of each layout before repeating any.
    static func spread(_ ranked: [CoverDocument], count: Int) -> [CoverDocument] {
        var picked: [CoverDocument] = []
        var rest: [CoverDocument] = []
        var layouts = Set<String>()
        for d in ranked {
            if layouts.insert(d.archetypeName).inserted { picked.append(d) } else { rest.append(d) }
        }
        return Array((picked + rest).prefix(count))
    }

    // MARK: Later rounds

    /// Eight new covers. Empty when everything is locked.
    static func next(favorite: CoverDocument, kept: [CoverDocument], locks: Set<RandomAspect>, seed: Int) -> [Cover] {
        let free = open(for: favorite, locks: locks)
        guard !free.isEmpty else { return [] }
        var rng = SeededRNG(seed: seed)
        var out: [Cover] = []
        var seen: [CoverDocument] = [favorite] + kept
        var slot = 0
        while out.count < size - 1 && slot < 40 {
            var candidates: [Cover] = []
            for _ in 0..<2 {
                let c = child(slot: slot, favorite: favorite, kept: kept, locks: locks, free: free, rng: &rng)
                if !seen.contains(where: { VersionHistory.sameDesign($0, c.document) }) { candidates.append(c) }
            }
            slot += 1
            guard let best = strongest(candidates) else { continue }
            out.append(best)
            seen.append(best.document)
        }
        return out
    }

    private static func strongest(_ covers: [Cover]) -> Cover? {
        if covers.count < 2 { return covers.first }
        var best: (Cover, Double)?
        for c in covers {
            let score = Critic.review(c.document).score
            if best == nil || score > best!.1 { best = (c, score) }
        }
        return best?.0
    }

    private static func child(slot: Int, favorite: CoverDocument, kept: [CoverDocument], locks: Set<RandomAspect>,
                              free: [RandomAspect], rng: inout SeededRNG) -> Cover {
        let layoutFree = !locks.contains(.layout)
        // With the layout free, take turns: the favorite, a kept cover, something new.
        if layoutFree && slot % 3 == 1 && !kept.isEmpty {
            let parent = kept[(slot / 3) % kept.count]
            var d = parent
            let label = vary(&d, aspects: pick(1, from: free.filter { $0 != .layout }, &rng), donor: favorite, rng: &rng)
            for a in RandomAspect.allCases where locks.contains(a) { carry(a, from: favorite, into: &d) }
            SmartRandomizer.restoreLockedLayers(from: favorite, into: &d)
            finish(&d)
            return Cover(document: d, label: label.isEmpty ? name(parent) : label)
        }
        if layoutFree && (slot % 3 == 2 || (slot % 3 == 1 && kept.isEmpty)) {
            var o = SmartRandomizer.Options()
            o.locks = locks
            var d = SmartRandomizer.randomize(favorite, options: o, recent: [], seed: rng.int(1_000_000))
            for a in RandomAspect.allCases where locks.contains(a) { carry(a, from: favorite, into: &d) }
            if locks.isEmpty { Critic.airOut(&d) } else { finish(&d) }
            return Cover(document: d, label: name(d))
        }
        // The favorite itself with one or two decisions changed, sometimes borrowed from a kept cover.
        var d = favorite
        let donor: CoverDocument? = !kept.isEmpty && rng.unit() < 0.5 ? kept[rng.int(kept.count)] : nil
        let label = vary(&d, aspects: pick(rng.unit() < 0.5 ? 1 : 2, from: free, &rng), donor: donor, rng: &rng)
        for l in favorite.layers where l.isLocked {
            if let i = d.index(of: l.id) { d.layers[i] = l }
        }
        finish(&d)
        return Cover(document: d, label: label.isEmpty ? name(favorite) : label)
    }

    private static func pick(_ n: Int, from items: [RandomAspect], _ rng: inout SeededRNG) -> [RandomAspect] {
        var pool = items
        var out: [RandomAspect] = []
        while out.count < n && !pool.isEmpty { out.append(pool.remove(at: rng.int(pool.count))) }
        return out
    }

    private static func finish(_ d: inout CoverDocument) {
        // The recipe no longer describes this cover; the randomizer reads the design itself instead.
        d.recipe = nil
        Critic.airOut(&d)
        Polisher.polish(&d)
    }

    // MARK: Changing one thing

    /// Changes the given parts, taking them from `donor` when there is one. Returns plain words for what changed.
    private static func vary(_ d: inout CoverDocument, aspects: [RandomAspect], donor: CoverDocument?, rng: inout SeededRNG) -> String {
        let genre = d.book.genre
        let style = GenreStyle.of(genre)
        var words: [String] = []
        // Colors before type and finishes, which may set colors of their own.
        for a in RandomAspect.allCases where aspects.contains(a) {
            if let donor, a != .layout, lockable(for: donor).contains(a) {
                carry(a, from: donor, into: &d)
            } else {
                switch a {
                case .layout:
                    Remixer.mirror(&d)
                case .colors:
                    var pool = style.moods + TemplateLibrary.palettes.filter { $0.moods.contains(genre) }.map(\.colors)
                    if !d.palette.isEmpty { pool.append(PaletteRoles(d.palette).complementary.colors) }
                    pool.removeAll { $0 == d.palette }
                    if !pool.isEmpty { Remixer.recolor(&d, to: PaletteRoles(pool[rng.int(pool.count)])) }
                case .fonts:
                    let current = d.textLayer(role: .title)?.textContent?.fontName
                    var pool = style.treatments + TemplateLibrary.extraPairings.filter { $0.moods.contains(genre) }.map(\.treatment)
                    pool.removeAll { $0.titleFont == current }
                    if !pool.isEmpty { Remixer.retype(&d, pool[rng.int(pool.count)]) }
                case .titleStyle:
                    restyleTitle(&d, rng: &rng)
                case .photoLook:
                    guard !style.effects.isEmpty else { break }
                    let e = style.effects[rng.int(style.effects.count)]
                    for j in d.layers.indices where d.layers[j].imageContent?.cutout == Cutout.none {
                        d.layers[j].effects = [EffectInstance(presetID: e, amount: 0.85)]
                    }
                case .background, .decorations:
                    break
                }
            }
            words.append(phrase(a))
        }
        let line = words.joined(separator: ", ")
        return line.prefix(1).uppercased() + String(line.dropFirst())
    }

    private static func phrase(_ a: RandomAspect) -> String {
        switch a {
        case .layout: return "flipped layout"
        case .colors: return "new colors"
        case .fonts: return "new fonts"
        case .titleStyle: return "new title style"
        case .photoLook: return "new photo look"
        case .background: return "new background"
        case .decorations: return "new trim"
        }
    }

    private static func restyleTitle(_ d: inout CoverDocument, rng: inout SeededRNG) {
        guard let title = d.textLayer(role: .title), let i = d.index(of: title.id), var t = title.textContent else { return }
        let presets = TextStylePreset.forGenre(d.book.genre).compactMap { TextStylePreset.preset($0) }.filter { $0.name != t.style.presetName }
        if presets.isEmpty || (t.style.isActive && rng.unit() < 0.25) {
            t.style = TextStyle()
            t.texture = .none
            t.gradientTo = nil
        } else {
            let preset = presets[rng.int(presets.count)]
            let color = t.color
            preset.apply(to: &t, palette: PaletteRoles(d.palette))
            if preset.category != "Light" && preset.category != "Genre" { t.color = color }
        }
        d.layers[i].textContent = t
    }

    /// Gives `d` one part of `source`'s design, exactly as it is there.
    static func carry(_ aspect: RandomAspect, from source: CoverDocument, into d: inout CoverDocument) {
        switch aspect {
        case .colors:
            guard !source.palette.isEmpty, d.palette != source.palette else { return }
            Remixer.recolor(&d, to: PaletteRoles(source.palette))
            d.palette = source.palette
        case .fonts:
            for (name, data) in source.fonts { d.fonts[name] = data }
            let author = source.textLayer(role: .author)?.textContent
            for i in d.layers.indices {
                guard var t = d.layers[i].textContent,
                      let s = source.textLayer(role: t.role)?.textContent ?? (t.role == .title ? nil : author) else { continue }
                t.fontName = s.fontName
                t.letterCase = s.letterCase
                t.tracking = s.tracking
                t.lineHeight = s.lineHeight
                d.layers[i].textContent = t
            }
        case .titleStyle:
            guard let from = source.textLayer(role: .title), let s = from.textContent,
                  let to = d.textLayer(role: .title), let i = d.index(of: to.id), var t = to.textContent else { return }
            t.style = s.style
            t.texture = s.texture
            t.gradientTo = s.gradientTo
            t.paintMix = s.paintMix
            t.strokeColor = s.strokeColor
            t.strokeWidth = s.strokeWidth
            t.glowColor = s.glowColor
            t.glowRadius = s.glowRadius
            d.layers[i].textContent = t
            d.layers[i].shadow = from.shadow
            d.layers[i].innerShadow = from.innerShadow
        case .photoLook:
            guard let from = source.photoLayers.first ?? source.layers.first(where: { $0.imageContent != nil }) else { return }
            for i in d.layers.indices where d.layers[i].imageContent != nil {
                d.layers[i].effects = from.effects
                d.layers[i].adjust = from.adjust
                d.layers[i].gradientMap = from.gradientMap
            }
        case .layout, .background, .decorations:
            // The layout is kept by starting from the favorite itself.
            break
        }
    }
}
