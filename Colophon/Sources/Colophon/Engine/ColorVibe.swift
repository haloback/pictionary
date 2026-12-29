import CoreGraphics
import Foundation

// MARK: - Perceptual color (OKLCH)

/// Lightness, chroma and hue as the eye sees them: a yellow and a blue with the same `l` look equally light,
/// which HSL gets badly wrong.
struct OKLCH {
    var l: Double
    var c: Double
    /// Degrees.
    var h: Double

    init(_ l: Double, _ c: Double, _ h: Double) {
        self.l = l
        self.c = c
        self.h = h
    }

    init(_ x: RGBA) {
        func lin(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let r = lin(x.r), g = lin(x.g), b = lin(x.b)
        let lms1 = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let lms2 = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let lms3 = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        l = 0.2104542553 * lms1 + 0.7936177850 * lms2 - 0.0040720468 * lms3
        let a = 1.9779984951 * lms1 - 2.4285922050 * lms2 + 0.4505937099 * lms3
        let bb = 0.0259040371 * lms1 + 0.7827717662 * lms2 - 0.8086757660 * lms3
        c = sqrt(a * a + bb * bb)
        h = atan2(bb, a) * 180 / .pi
        if h < 0 { h += 360 }
    }

    private static func linear(_ l: Double, _ c: Double, _ h: Double) -> (Double, Double, Double) {
        let a = c * cos(h * .pi / 180), b = c * sin(h * .pi / 180)
        let x = pow(l + 0.3963377774 * a + 0.2158037573 * b, 3)
        let y = pow(l - 0.1055613458 * a - 0.0638541728 * b, 3)
        let z = pow(l - 0.0894841775 * a - 1.2914855480 * b, 3)
        return (4.0767416621 * x - 3.3077115913 * y + 0.2309699292 * z,
                -1.2684380046 * x + 2.6097574011 * y - 0.3413193965 * z,
                -0.0041960863 * x - 0.7034186147 * y + 1.7076147010 * z)
    }

    /// The nearest color a screen can show, giving up strength before hue or lightness.
    func rgba(_ alpha: Double = 1) -> RGBA {
        let l = self.l.clamped01
        func fits(_ v: (Double, Double, Double)) -> Bool { min(v.0, v.1, v.2) >= -0.0005 && max(v.0, v.1, v.2) <= 1.0005 }
        var out = OKLCH.linear(l, max(0, c), h)
        if !fits(out) {
            var lo = 0.0, hi = max(0, c)
            for _ in 0..<18 {
                let mid = (lo + hi) / 2
                if fits(OKLCH.linear(l, mid, h)) { lo = mid } else { hi = mid }
            }
            out = OKLCH.linear(l, lo, h)
        }
        func enc(_ v: Double) -> Double { v <= 0.0031308 ? 12.92 * max(0, v) : 1.055 * pow(v, 1 / 2.4) - 0.055 }
        return RGBA(enc(out.0), enc(out.1), enc(out.2), alpha)
    }

    /// Shortest way around the wheel from `a` to `b`, −180...180.
    static func turn(_ a: Double, _ b: Double) -> Double {
        var d = (b - a).truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 }
        if d < -180 { d += 360 }
        return d
    }

    static func mix(_ p: OKLCH, _ q: OKLCH, _ t: Double) -> OKLCH {
        let a = (p.c * cos(p.h * .pi / 180), p.c * sin(p.h * .pi / 180)), b = (q.c * cos(q.h * .pi / 180), q.c * sin(q.h * .pi / 180))
        let x = a.0 + (b.0 - a.0) * t, y = a.1 + (b.1 - a.1) * t
        return OKLCH(p.l + (q.l - p.l) * t, sqrt(x * x + y * y), atan2(y, x) * 180 / .pi)
    }
}

// MARK: - One color, a whole mood

/// Four ways one color can set the mood of a whole cover.
enum ColorVibe: String, CaseIterable, Identifiable {
    case moody = "Moody", bold = "Bold", soft = "Soft", contrast = "Contrast"
    var id: String { rawValue }

    /// Everything a cover needs, worked out from the one color.
    struct Scheme {
        var ground: OKLCH
        var ink: OKLCH
        var accent: OKLCH
        var second: OKLCH

        var palette: [RGBA] { [ground, accent, ink, second].map { $0.rgba() } }
    }

    func scheme(_ color: RGBA) -> Scheme {
        let s = OKLCH(color)
        let gray = s.c < 0.025
        // Dark yellow turns muddy green to the eye; leaning it toward orange keeps it golden.
        let deepHue = (80...125).contains(s.h) ? s.h - 25 : s.h
        let pale = OKLCH(0.96, gray ? 0 : 0.016, s.h)
        // A gray has no opposite, so red plays that part: black, white and red never fails.
        let opposite = gray ? 28 : s.h + 180
        switch self {
        case .moody:
            return Scheme(ground: OKLCH(0.19, min(s.c * 0.45, 0.05), deepHue), ink: pale,
                          accent: OKLCH(max(s.l, 0.64), s.c, s.h), second: OKLCH(0.4, s.c * 0.6, deepHue))
        case .bold:
            // The chosen color stays exactly as picked, so on a mid-tone the type goes as far from it as it can.
            let deep = OKLCH(0.12, min(s.c * 0.3, 0.02), deepHue), bright = OKLCH(0.99, gray ? 0 : 0.005, s.h)
            let light = bright.rgba().contrast(with: color) >= deep.rgba().contrast(with: color)
            return Scheme(ground: s, ink: light ? bright : deep,
                          accent: OKLCH(light ? 0.88 : 0.34, 0.075, opposite), second: OKLCH(s.l + (s.l > 0.55 ? -0.14 : 0.14), s.c, s.h))
        case .soft:
            return Scheme(ground: OKLCH(0.94, min(s.c * 0.25, 0.035), s.h), ink: OKLCH(0.27, min(s.c * 0.5, 0.07), deepHue),
                          accent: OKLCH(s.l.clamped(0.48, 0.7), s.c, s.h), second: OKLCH(0.8, s.c * 0.55, s.h))
        case .contrast:
            let l = max(s.l, 0.68)
            return Scheme(ground: OKLCH(0.28, 0.075, opposite), ink: pale,
                          accent: OKLCH(l, s.c, s.h), second: OKLCH(0.45, 0.09, opposite))
        }
    }

    // MARK: Applying it

    /// The cover in this mood. Layout, typefaces and wording stay; every color follows, photos get a matching light,
    /// and type that would get lost is corrected. Locked parts keep their colors.
    func apply(_ color: RGBA, to doc: CoverDocument) -> (document: CoverDocument, report: CriticReport) {
        let s = scheme(color)
        let map = ColorMap(from: doc, to: s)
        var d = doc
        d.background = map(d.background)
        d.palette = s.palette
        for i in d.layers.indices where !d.layers[i].isLocked { ColorVibe.recolor(&d.layers[i], map, s) }

        // Small type needs more contrast than the plain mapping promises, above all over photos.
        if let bg = Polisher.backgroundSample(d) {
            let choices = [s.ink, s.ground, s.accent].map { $0.rgba() }
            for i in d.layers.indices where !d.layers[i].isLocked {
                guard var t = d.layers[i].textContent else { continue }
                let back = PixelSampler.stats(bg, region: d.layers[i].frame).mean
                guard t.color.contrast(with: back) < 4.5 else { continue }
                let better = ColorAdvisor.bestText(on: back, candidates: choices, minimum: 4.5)
                t.color = better
                if t.gradientTo != nil {
                    let o = OKLCH(better)
                    t.gradientTo = OKLCH(o.l + (o.l > 0.5 ? -0.08 : 0.08), o.c + 0.02, s.accent.h).rgba()
                }
                d.layers[i].textContent = t
            }
        }
        var report = Critic.repair(&d, geometry: false, palette: PaletteRoles(s.palette))
        // Repair works on type; anything the author locked goes back exactly as it was.
        var restored = false
        // A shadow helps type on a picture; on flat color it only looks cheap.
        if let bg = Polisher.backgroundSample(d) {
            for i in d.layers.indices {
                guard let t = d.layers[i].textContent, d.layers[i].shadow != nil, let was = doc.layer(d.layers[i].id), was.shadow == nil else { continue }
                let stats = PixelSampler.stats(bg, region: d.layers[i].frame)
                if stats.busyness < 0.06 && t.color.contrast(with: stats.mean) >= t.role.minimumContrast {
                    d.layers[i].shadow = nil
                    restored = true
                }
            }
        }
        for l in doc.layers where l.isLocked {
            if let i = d.index(of: l.id), d.layers[i] != l {
                d.layers[i] = l
                restored = true
            }
        }
        if restored { report = Critic.review(d) }
        return (d, report)
    }

    private static let styleColors: [WritableKeyPath<TextStyle, RGBA?>] = [
        \.innerGlowColor, \.outlineColor, \.outline2Color, \.outline3Color, \.hollowColor, \.innerOutlineColor, \.outerGlowColor,
        \.extrudeColor, \.longShadowColor, \.patternColor, \.patternColor2, \.stitchColor, \.echoColor, \.echoColor2, \.smokeColor, \.overprintColor
    ]

    private static func recolor(_ l: inout Layer, _ map: ColorMap, _ s: Scheme) {
        if let stops = l.gradientMap, stops.count > 1 {
            // Tones keep their order, dark to light, so the picture never turns into a negative.
            let ends = [s.ground, s.ink].sorted { $0.l < $1.l }
            let dark = OKLCH(min(ends[0].l, 0.3), ends[0].c, ends[0].h), light = OKLCH(max(ends[1].l, 0.85), ends[1].c, ends[1].h)
            l.gradientMap = stops.indices.map { k in
                let t = Double(k) / Double(stops.count - 1)
                if stops.count > 2, k > 0, k < stops.count - 1 { return OKLCH(dark.l + (light.l - dark.l) * t, s.accent.c, s.accent.h).rgba(stops[k].a) }
                return OKLCH.mix(dark, light, t).rgba(stops[k].a)
            }
        }
        switch l.content {
        case .text(var t):
            t.color = map(t.color)
            t.gradientTo = t.gradientTo.map { map($0) }
            t.strokeColor = t.strokeColor.map { map($0) }
            t.glowColor = t.glowColor.map { map($0) }
            t.flourishColor = t.flourishColor.map { map($0) }
            for k in styleColors { if let c = t.style[keyPath: k] { t.style[keyPath: k] = map(c) } }
            l.content = .text(t)
        case .fill(var f):
            if f.style == .scrim || f.colors.allSatisfy({ $0.a < 0.95 }) && !f.colors.isEmpty {
                f.colors = f.colors.map { map.scrim($0) }
            } else {
                f.colors = f.colors.map { map($0) }
            }
            l.content = .fill(f)
            if f.style == .material { tint(&l, s, 0.6) }
        case .shape(var x):
            x.fill = x.fill.map { map($0) }
            x.stroke = x.stroke.map { map($0) }
            l.content = .shape(x)
        case .decor(var x):
            x.color = map(x.color)
            x.color2 = x.color2.map { map($0) }
            l.content = .decor(x)
        case .illustration(var x):
            x.color = map(x.color)
            x.color2 = x.color2.map { map($0) }
            l.content = .illustration(x)
        case .image:
            if l.gradientMap == nil { tint(&l, s, 0.45) }
        case .paint:
            tint(&l, s, 0.6)
        }
    }

    /// The mood's light on a picture: its deep color in the shadows, a pale one in the highlights.
    private static func tint(_ l: inout Layer, _ s: Scheme, _ amount: Double) {
        let deep = s.ground.l < 0.5 ? s.ground : s.accent
        l.adjust.shadowTint = OKLCH(0.32, max(deep.c, min(s.accent.c, 0.07)), deep.h).rgba()
        l.adjust.highlightTint = OKLCH(0.88, min(s.accent.c, 0.07), s.accent.h).rgba()
        l.adjust.tintAmount = amount
        l.adjust.warmth = 0
    }
}

/// Moves each color to the one doing the same job in the new scheme: background, type, accent, or a shade between.
struct ColorMap {
    private let ground: (old: OKLCH, new: OKLCH)
    private let ink: (old: OKLCH, new: OKLCH)
    private let accent: OKLCH?
    private let scheme: ColorVibe.Scheme

    init(from doc: CoverDocument, to s: ColorVibe.Scheme) {
        let base = doc.layers.first { l in
            guard let f = l.fillContent else { return false }
            return l.isVisible && l.frame.area > 0.5 && !l.clipToBelow && l.blend == .normal && f.style != .scrim && f.colors.first.map { $0.a > 0.95 } == true
        }
        let g = OKLCH(base?.fillContent?.colors.first ?? doc.background)
        var k = OKLCH(doc.textLayer(role: .title)?.textContent?.color ?? .nearWhite)
        // Type too close to the ground (a finish or a backing carries it) says nothing about the light and dark ends.
        if abs(k.l - g.l) < 0.25 { k = OKLCH(g.l > 0.55 ? 0.15 : 0.96, 0, 0) }
        ground = (g, s.ground)
        ink = (k, s.ink)
        scheme = s
        var best: OKLCH?
        for c in ColorMap.colors(doc).map({ OKLCH($0) }) where ColorMap.isAccent(c, g, k) && c.c > (best?.c ?? 0) { best = c }
        accent = best
    }

    private static func isAccent(_ c: OKLCH, _ g: OKLCH, _ k: OKLCH) -> Bool {
        guard c.c > 0.06 else { return false }
        func sameHue(_ e: OKLCH) -> Bool { e.c > 0.04 && abs(OKLCH.turn(e.h, c.h)) < 25 }
        // A shade of the ground is still ground; gold beside cream type is an accent all the same.
        return !sameHue(g) && !(sameHue(k) && abs(k.l - c.l) < 0.1)
    }

    private static func colors(_ doc: CoverDocument) -> [RGBA] {
        doc.layers.filter(\.isVisible).flatMap { l -> [RGBA] in
            switch l.content {
            case .text(let t): return [t.color, t.gradientTo, t.flourishColor].compactMap { $0 }
            case .fill(let f): return f.style == .scrim ? [] : f.colors
            case .shape(let x): return [x.fill, x.stroke].compactMap { $0 }
            case .decor(let x): return [x.color, x.color2].compactMap { $0 }
            case .illustration(let x): return [x.color, x.color2].compactMap { $0 }
            case .image, .paint: return []
            }
        }
    }

    /// A see-through layer that fades the picture toward the ground keeps doing that, so a dark cover gone pale
    /// gets a pale fade; one that works against the ground only picks up the hue.
    func scrim(_ color: RGBA) -> RGBA {
        let o = OKLCH(color)
        let follows = abs(o.l - ground.old.l) < 0.4
        return OKLCH(follows ? ground.new.l : o.l, follows ? ground.new.c : min(ground.new.c, 0.05), ground.new.h).rgba(color.a)
    }

    func callAsFunction(_ color: RGBA) -> RGBA {
        let c = OKLCH(color)
        if let a = accent, ColorMap.isAccent(c, ground.old, ink.old) {
            // A clearly different second accent stays different.
            let far = abs(OKLCH.turn(a.h, c.h)) > 60
            let to = far ? scheme.second : scheme.accent
            let shift = far ? 0 : (c.l - a.l) * 0.6
            return OKLCH((to.l + shift).clamped(0.08, 0.98), to.c * (far ? 1 : min(1, c.c / a.c)), to.h).rgba(color.a)
        }
        // Everything else sits somewhere on the way from the ground to the type.
        let span = ink.old.l - ground.old.l
        let t = ((c.l - ground.old.l) / span).clamped(-0.25, 1.15)
        if t < 0 { return OKLCH((ground.new.l + t * (ink.new.l - ground.new.l)).clamped(0.05, 0.99), ground.new.c, ground.new.h).rgba(color.a) }
        return OKLCH.mix(ground.new, ink.new, min(t, 1)).rgba(color.a)
    }
}

// MARK: - Choosing

/// One finished mood, ready to show and use.
struct VibeLook: Identifiable {
    let vibe: ColorVibe
    let document: CoverDocument
    let score: Double
    let image: CGImage?
    var id: String { vibe.id }
}

enum VibeFinder {
    /// All four moods of one color, in a fixed order. Slow (renders and judges each): call off the main thread.
    static func looks(_ color: RGBA, for doc: CoverDocument, stop: () -> Bool = { false }) -> [VibeLook] {
        var out: [VibeLook] = []
        for v in ColorVibe.allCases {
            if stop() { return [] }
            let r = v.apply(color, to: doc)
            let img = CoverRenderer.shared.render(r.document, size: CGSize(width: 240, height: (240 * doc.canvas.aspect).rounded()), quality: .preview)
            out.append(VibeLook(vibe: v, document: r.document, score: r.report.score, image: img))
        }
        return out
    }

    /// The mood this book asks for, unless it comes out clearly weaker than another.
    static func suited(to book: BookInfo) -> [ColorVibe] {
        let tags = BriefMood.analyze(title: book.title, subtitle: book.subtitle, tagline: book.tagline).tags
        if let t = tags.first {
            if ["dark", "tense", "eerie", "gritty", "cosmic", "cold"].contains(t) { return [.moody, .contrast] }
            if ["romantic", "cozy", "quiet", "dreamy", "elegant"].contains(t) { return [.soft, .bold] }
            if ["bold", "bright", "playful"].contains(t) { return [.bold, .soft] }
        }
        switch book.genre {
        case .thriller, .mystery, .horror, .scienceFiction, .fantasy, .historical: return [.moody, .contrast]
        case .romance, .cozy, .memoir: return [.soft, .bold]
        case .literary, .youngAdult, .nonfiction: return [.bold, .contrast]
        }
    }

    static func best(_ looks: [VibeLook], for book: BookInfo) -> VibeLook? {
        let order = suited(to: book)
        func value(_ l: VibeLook) -> Double { l.score + (l.vibe == order.first ? 8 : l.vibe == order.last ? 4 : 0) }
        return looks.max { value($0) < value($1) }
    }

    /// Six colors to start from: the cover's own, then its genre's, then a spread around the wheel.
    static func starters(for doc: CoverDocument) -> [RGBA] {
        let own = doc.palette
        let genre = GenreStyle.of(doc.book.genre).moods.flatMap { $0 }
        let wheel = ["C8322B", "E8A628", "2F7A4F", "1F6F8B", "2C3E8F", "8E3B7A", "E27396"].map { RGBA(hex: $0) }
        var out: [RGBA] = []
        func take(_ pool: [RGBA], _ most: Int) {
            for c in pool where out.count < most && OKLCH(c).c > 0.07 && !out.contains(where: { $0.distance(to: c) < 24 }) { out.append(c) }
        }
        take(own, 2)
        take(genre, 4)
        take(wheel, 6)
        return out
    }
}
