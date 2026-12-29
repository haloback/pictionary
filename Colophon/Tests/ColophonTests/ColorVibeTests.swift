import AppKit
import XCTest
@testable import Colophon

final class ColorVibeTests: XCTestCase {
    private let seeds = ["C8322B", "F4C430", "2F7A4F", "1F6F8B", "E27396", "111214", "F7F4EE", "808080"].map { RGBA(hex: $0) }

    private func cover(dark: Bool) -> CoverDocument {
        let ground = RGBA(hex: dark ? "121417" : "F1EBDD"), ink = RGBA(hex: dark ? "F1EBDD" : "121417")
        var d = CoverDocument()
        d.book = BookInfo(title: "The Salt Orchard", subtitle: "A Novel", author: "Ines Valcourt", genre: .literary)
        d.background = ground
        d.palette = [ground, RGBA(hex: "E8A628"), ink]
        d.layers = [Layer.fill(.solid, colors: [ground]),
                    Layer.shape(.ellipse, fill: RGBA(hex: "E8A628"), frame: NRect(0.6, 0.6, 0.2, 0.13)),
                    Layer.text("The Salt\nOrchard", role: .title, frame: NRect(0.08, 0.2, 0.84, 0.3), font: "Didot-Bold", color: ink),
                    Layer.text("Ines Valcourt", role: .author, frame: NRect(0.15, 0.85, 0.7, 0.04), font: "Didot", color: ink)]
        return d
    }

    func testPerceptualColorsRoundTrip() {
        for c in seeds + [.black, .white] { XCTAssertLessThan(OKLCH(c).rgba().distance(to: c), 0.6, c.hex) }
        // Out of reach on a screen: strength gives way, hue and lightness hold.
        let far = OKLCH(OKLCH(0.6, 0.6, 150).rgba())
        XCTAssertEqual(far.l, 0.6, accuracy: 0.02)
        XCTAssertLessThan(abs(OKLCH.turn(far.h, 150)), 3)
    }

    func testEveryMoodOfEveryColorKeepsTheTypeReadable() {
        for dark in [true, false] {
            let d = cover(dark: dark)
            for seed in seeds {
                for v in ColorVibe.allCases {
                    let r = v.apply(seed, to: d)
                    let what = "\(v.rawValue) \(seed.hex) dark \(dark)"
                    let title = r.document.textLayer(role: .title)!.id
                    // Hairline type on a mid-tone can measure a little soft, but the title never does and nothing gets lost.
                    XCTAssertFalse(r.report.issues.contains { $0.kind == .legibility && ($0.layerID == title || $0.severity == .fail || v != .bold) }, what)
                    let bg = r.document.layers[0].fillContent!.colors[0]
                    for l in r.document.layers {
                        if let t = l.textContent { XCTAssertGreaterThanOrEqual(t.color.contrast(with: bg), 4.5, what) }
                    }
                    let ground = r.document.layers[0].fillContent!.colors[0]
                    let circle = r.document.layers.first { $0.shapeContent != nil }!.shapeContent!.fill!
                    XCTAssertGreaterThan(circle.distance(to: ground), 15, "the shape vanished: " + what)
                }
            }
        }
    }

    func testTheChosenColorLeads() {
        let blue = RGBA(hex: "1F6F8B")
        for dark in [true, false] {
            let bold = ColorVibe.bold.apply(blue, to: cover(dark: dark)).document
            XCTAssertLessThan(bold.layers[0].fillContent!.colors[0].distance(to: blue), 2)
            for v in [ColorVibe.moody, .soft, .contrast] {
                let d = v.apply(blue, to: cover(dark: dark)).document
                let accent = OKLCH(d.layers.first { $0.shapeContent != nil }!.shapeContent!.fill!)
                XCTAssertLessThan(abs(OKLCH.turn(accent.h, OKLCH(blue).h)), 12, v.rawValue)
            }
            XCTAssertLessThan(OKLCH(ColorVibe.moody.apply(blue, to: cover(dark: dark)).document.background).l, 0.3)
            XCTAssertGreaterThan(OKLCH(ColorVibe.soft.apply(blue, to: cover(dark: dark)).document.background).l, 0.85)
        }
    }

    /// Fades used to be nearly gray, which turned a red cover brown.
    func testFadesCarryTheChosenColor() {
        let red = RGBA(hex: "C8322B")
        var d = cover(dark: true)
        d.layers.insert(Layer.fill(.scrim, colors: [d.background], frame: NRect(0, 0, 1, 0.5)), at: 1)
        let r = ColorVibe.bold.apply(red, to: d).document
        XCTAssertLessThan(r.layers[1].fillContent!.colors[0].distance(to: red), 2)
    }

    func testGoldBesideCreamTypeTakesTheNewAccent() {
        var d = cover(dark: true)
        d.layers[2].textContent?.color = RGBA(hex: "F3E3B8")
        d.layers[1].shapeContent?.fill = RGBA(hex: "C9A24A")
        let r = ColorVibe.moody.apply(RGBA(hex: "E27396"), to: d).document
        XCTAssertLessThan(r.layers[1].shapeContent!.fill!.distance(to: RGBA(hex: "E27396")), 12)
    }

    func testOnlyColorsChangeAndLockedPartsKeepTheirs() {
        var d = cover(dark: true)
        d.layers[1].isLocked = true
        let r = ColorVibe.soft.apply(RGBA(hex: "C8322B"), to: d).document
        for l in d.layers {
            let n = r.layer(l.id)
            XCTAssertEqual(n?.frame, l.frame)
            XCTAssertEqual(n?.textContent?.text, l.textContent?.text)
            XCTAssertEqual(n?.textContent?.fontName, l.textContent?.fontName)
        }
        XCTAssertEqual(r.layer(d.layers[1].id), d.layers[1])
    }

    func testStartersAreDistinctColors() {
        for g in Genre.allCases {
            var d = cover(dark: true)
            d.book.genre = g
            let s = VibeFinder.starters(for: d)
            XCTAssertEqual(s.count, 6, g.label)
            XCTAssertEqual(Set(s).count, 6)
        }
    }

    @MainActor
    private func settle(_ m: EditorModel) {
        let end = Date().addingTimeInterval(60)
        while m.isFindingVibes && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        XCTAssertFalse(m.isFindingVibes)
    }

    @MainActor
    func testTryingColorsNeverDriftsAndGoesBack() {
        let m = EditorModel()
        let start = cover(dark: true)
        m.document = start
        m.matchCover(to: RGBA(hex: "C8322B")); settle(m)
        XCTAssertNotNil(m.currentVibe)
        XCTAssertNotEqual(m.document.layers, start.layers)
        m.matchCover(to: RGBA(hex: "2F7A4F")); settle(m)
        // The same as going straight to green: red left nothing behind.
        let straight = m.currentVibe!.apply(RGBA(hex: "2F7A4F"), to: start).document
        XCTAssertEqual(m.document.background, straight.background)
        XCTAssertEqual(m.document.layers.map(\.textContent?.color), straight.layers.map(\.textContent?.color))
        let soft = m.vibeLooks.first { $0.vibe == .soft }!
        m.chooseVibe(soft)
        m.matchCover(to: RGBA(hex: "1F6F8B")); settle(m)
        XCTAssertEqual(m.currentVibe, .soft, "a mood picked by hand stays")
        m.dropVibe()
        XCTAssertEqual(m.document.layers, start.layers)
        XCTAssertEqual(m.document.background, start.background)
        XCTAssertTrue(m.canUndo)
    }

    @MainActor
    func testPickingAPartClosesTheColorsPanel() {
        let m = EditorModel()
        m.document = cover(dark: true)
        m.selection = m.document.layers[2].id
        m.showColors = true
        XCTAssertNil(m.selection)
        m.selection = m.document.layers[2].id
        XCTAssertFalse(m.showColors)
    }
}

/// A sheet of very different covers, each beside its four moods.
final class ColorVibeSampleRenderTests: XCTestCase {
    func testRenderMoodSheet() throws {
        guard let dir = ProcessInfo.processInfo.environment["COLOPHON_SAMPLES"] else { throw XCTSkip("COLOPHON_SAMPLES not set") }
        let genres: [Genre] = [.literary, .thriller, .romance, .fantasy, .cozy, .scienceFiction]
        let colors = ["1F6F8B", "C8322B", "E27396", "2F7A4F", "F4C430", "8E3B7A"].map { RGBA(hex: $0) }
        var docs = genres.compactMap { g in SignatureLibrary.all.first { $0.genre == g } }
            .map { SignatureLibrary.build($0, palette: 0, base: SignatureLibrary.sampleDocument($0)) }
        // One with a real photo under the type.
        if let photos = ProcessInfo.processInfo.environment["COLOPHON_PHOTOS"],
           let data = try? Data(contentsOf: URL(fileURLWithPath: photos).appendingPathComponent("sig/landscape.jpg")) {
            var d = CoverDocument()
            d.book = BookInfo(title: "Above the Fog", subtitle: "A Novel", author: "Ines Valcourt", genre: .historical)
            let id = d.addAsset(data)
            d.layers = [Layer.image(id),
                        Layer.fill(.scrim, colors: [RGBA(hex: "0B0C10")], frame: NRect(0, 0, 1, 0.5), angle: 270, intensity: 0.8),
                        Layer.text("Above\nthe Fog", role: .title, frame: NRect(0.08, 0.08, 0.84, 0.25), font: "Didot-Bold", color: .nearWhite),
                        Layer.text("Ines Valcourt", role: .author, frame: NRect(0.15, 0.88, 0.7, 0.05), font: "Didot", color: .nearWhite)]
            docs[docs.count - 1] = d
        }
        let w = 200, h = 320, gap = 14
        let ctx = try XCTUnwrap(Gfx.context(5 * (w + gap) + gap + 20, docs.count * (h + gap) + gap))
        ctx.setFillColor(RGBA(hex: "04090C").cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
        for (r, d) in docs.enumerated() {
            let all = [d] + ColorVibe.allCases.map { $0.apply(colors[r], to: d).document }
            let y = ctx.height - (r + 1) * (h + gap)
            ctx.setFillColor(colors[r].cgColor)
            ctx.fill(CGRect(x: gap + w + gap, y: y, width: 14, height: h))
            for (c, x) in all.enumerated() {
                let img = try XCTUnwrap(CoverRenderer.shared.render(x, size: CGSize(width: w, height: h), quality: .preview))
                ctx.draw(img, in: CGRect(x: gap + c * (w + gap) + (c > 0 ? 20 : 0), y: y, width: w, height: h))
            }
        }
        let rep = NSBitmapImageRep(cgImage: try XCTUnwrap(ctx.makeImage()))
        let url = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url.appendingPathComponent("color-moods.png"))
    }
}
