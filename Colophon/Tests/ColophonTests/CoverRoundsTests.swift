import AppKit
import SwiftUI
import XCTest
@testable import Colophon

final class CoverRoundsTests: XCTestCase {
    private func brief(_ genre: Genre = .literary) -> CoverDocument {
        var d = CoverDocument()
        d.book = BookInfo(title: "The Salt Orchard", subtitle: "A Novel", author: "Ines Valcourt", genre: genre)
        return d
    }

    private func textFrames(_ d: CoverDocument) -> [NRect] { d.layers.filter { $0.textContent != nil }.map(\.frame) }

    func testFirstRoundIsNineDifferentCovers() {
        let r = CoverRounds.first(base: brief(), seed: 5)
        XCTAssertEqual(r.count, CoverRounds.size)
        XCTAssertGreaterThanOrEqual(Set(r.map(\.label)).count, 6, "\(r.map(\.label))")
        XCTAssertFalse(r.contains { $0.label.hasPrefix("Signature") })
        for c in r { XCTAssertNotNil(c.document.textLayer(role: .title)) }
    }

    func testLockedPartsComeFromTheFavorite() throws {
        let first = CoverRounds.first(base: brief(), seed: 11)
        let fav = first[0].document
        let kept = [first[3].document, first[5].document]
        let locks: Set<RandomAspect> = [.colors, .fonts]
        let next = CoverRounds.next(favorite: fav, kept: kept, locks: locks, seed: 3)
        XCTAssertEqual(next.count, CoverRounds.size - 1)
        let font = try XCTUnwrap(fav.textLayer(role: .title)?.textContent?.fontName)
        for c in next {
            XCTAssertEqual(c.document.palette, fav.palette, c.label)
            XCTAssertEqual(c.document.textLayer(role: .title)?.textContent?.fontName, font, c.label)
        }
    }

    func testLockedLayoutKeepsEveryLineInPlace() {
        let first = CoverRounds.first(base: brief(.thriller), seed: 21)
        let fav = first[1].document
        let next = CoverRounds.next(favorite: fav, kept: [first[2].document], locks: [.layout], seed: 8)
        XCTAssertGreaterThanOrEqual(next.count, 6)
        for c in next { XCTAssertEqual(textFrames(c.document), textFrames(fav), c.label) }
    }

    func testNoTwoCoversInARoundAreTheSameAndSeedsRepeat() {
        let fav = CoverRounds.first(base: brief(), seed: 2)[0].document
        let a = CoverRounds.next(favorite: fav, kept: [], locks: [.layout], seed: 9)
        let b = CoverRounds.next(favorite: fav, kept: [], locks: [.layout], seed: 9)
        XCTAssertEqual(a.map(\.label), b.map(\.label))
        for i in a.indices {
            XCTAssertFalse(VersionHistory.sameDesign(a[i].document, fav))
            for j in a.indices where j > i { XCTAssertFalse(VersionHistory.sameDesign(a[i].document, a[j].document)) }
        }
    }

    func testEverythingLockedLeavesNothingToDesign() {
        let fav = CoverRounds.first(base: brief(), seed: 2)[0].document
        XCTAssertTrue(CoverRounds.next(favorite: fav, kept: [], locks: Set(RandomAspect.allCases), seed: 1).isEmpty)
        XCTAssertFalse(CoverRounds.lockable(for: fav).contains(.photoLook), "no photo, no photo lock")
    }

    @MainActor
    func testRoundsOnTheModel() {
        let model = EditorModel()
        model.document = brief()
        let covers = CoverRounds.first(base: brief(), seed: 4).map { Variation(document: $0.document, thumbnail: nil, label: $0.label) }
        model.rounds = [CoverRound(covers: covers, favoriteID: covers[0].id)]
        model.wallLocks = [.colors]
        model.toggleFavorite(covers[2].id)
        XCTAssertEqual(model.round?.kept.map(\.id), [covers[2].id])
        XCTAssertEqual(model.wallLocks, [.colors], "keeping a cover leaves the locks alone")
        model.setFavorite(covers[2].id)
        XCTAssertEqual(model.round?.favorite?.id, covers[2].id)
        XCTAssertTrue(model.round?.kept.isEmpty ?? false)
        XCTAssertTrue(model.wallLocks.isEmpty, "locks were about the old favorite")

        // A change made in the studio is on the wall afterwards, and so is a title edited since.
        model.document.book.title = "Salt"
        model.adopt(covers[2])
        XCTAssertEqual(model.document.textLayer(role: .title)?.textContent?.text, "Salt")
        model.mutate { $0.background = RGBA(hex: "123456") }
        model.backToWall()
        XCTAssertEqual(model.screen, .variations)
        XCTAssertEqual(model.rounds.count, 1)
        XCTAssertEqual(model.round?.favorite?.document.background, RGBA(hex: "123456"))
    }

    // MARK: Studio

    func testAdviceRaisesTheScoreAndSaysWhatItTouches() throws {
        var d = brief()
        d.palette = [RGBA(hex: "121212"), RGBA(hex: "E8562A"), RGBA(hex: "F1EBDD")]
        d.background = RGBA(hex: "D9D4C7")
        d.layers = [Layer.fill(.solid, colors: [RGBA(hex: "D9D4C7")]),
                    Layer.text("The Salt\nOrchard", role: .title, frame: NRect(0.3, 0.45, 0.4, 0.04), font: "Didot", color: RGBA(hex: "E6E0D2")),
                    Layer.text("Ines Valcourt", role: .author, frame: NRect(0.15, 0.85, 0.7, 0.04), font: "Didot", color: RGBA(hex: "E6E0D2"))]
        let a = try XCTUnwrap(StudioAdvice.find(for: d))
        XCTAssertGreaterThan(a.report.score, a.from)
        XCTAssertFalse(a.changes.isEmpty)
        XCTAssertTrue(a.headline.hasPrefix("The art director would "))
    }

    /// Many checks at once used to block every thread Vision was waiting for, and nothing ever finished.
    func testManyChecksAtOnceAllFinish() {
        let d = CoverComposer.variations(base: brief(), count: 1, seed: 3)[0]
        let done = expectation(description: "all checks finish")
        done.expectedFulfillmentCount = 24
        for i in 0..<24 {
            Task.detached {
                let score = await Heavy.run(i % 2 == 0 ? .utility : .userInitiated) { Critic.review(d).score }
                XCTAssertGreaterThan(score, 0)
                done.fulfill()
            }
        }
        wait(for: [done], timeout: 180)
    }

    func testACancelledCheckStopsEarly() async {
        let d = CoverComposer.variations(base: brief(), count: 1, seed: 3)[0]
        XCTAssertEqual(AutoImprover.run(d, target: 101, stop: { true }).steps, 0)
        let t = Task { await Heavy.run(.utility, stoppable: { stop -> Bool in
            let end = Date().addingTimeInterval(30)
            while !stop() && Date() < end { usleep(5_000) }
            return stop()
        }) }
        t.cancel()
        let stopped = await t.value
        XCTAssertTrue(stopped)
    }

    /// A speckled title used to score 100 because the specks that survive are dark.
    func testAPatchyTitleLosesPointsAndGetsCleanedUp() throws {
        var d = brief()
        d.palette = [RGBA(hex: "F1EBDD"), RGBA(hex: "C8553D"), RGBA(hex: "121212")]
        d.background = RGBA(hex: "F1EBDD")
        d.layers = [Layer.fill(.solid, colors: [RGBA(hex: "F1EBDD")]),
                    Layer.text("The Salt\nOrchard", role: .title, frame: NRect(0.08, 0.2, 0.84, 0.3), font: "Didot-Bold", color: RGBA(hex: "121212")),
                    Layer.text("Ines Valcourt", role: .author, frame: NRect(0.15, 0.85, 0.7, 0.04), font: "Didot", color: RGBA(hex: "121212"))]
        let clean = Critic.review(d)
        XCTAssertFalse(clean.issues.contains { $0.kind == .patchy })
        d.layers[1].textContent?.style.wear = .grunge
        d.layers[1].textContent?.style.wearAmount = 1
        d.layers[1].textContent?.style.photoTexture = 1
        let base = try XCTUnwrap(Critic.inkBase(d))
        let solid = try XCTUnwrap(Critic.solidity(d, layer: d.layers[1], base: base))
        XCTAssertLessThan(solid, Critic.minimumSolidity)
        let worn = Critic.review(d)
        XCTAssertTrue(worn.issues.contains { $0.kind == .patchy })
        XCTAssertLessThan(worn.score, clean.score)
        let fixed = AutoImprover.run(d, target: 100, maxSteps: 3)
        XCTAssertFalse(fixed.report.issues.contains { $0.kind == .patchy })
    }

    func testASqueezedTitleGetsRoom() {
        var d = brief()
        d.layers = [Layer.text("The Salt", role: .title, frame: NRect(0.1, 0.3, 0.8, 0.2), font: "Didot", color: .ink),
                    Layer.text("A Novel", role: .subtitle, frame: NRect(0.3, 0.5, 0.4, 0.03), font: "Didot", color: .ink)]
        XCTAssertTrue(Critic.isTight(d.layers[0].frame, d.layers[1].frame))
        Critic.airOut(&d)
        XCTAssertFalse(Critic.isTight(d.layers[0].frame, d.layers[1].frame))
        XCTAssertEqual(d.layers[1].frame.y - d.layers[0].frame.maxY, Critic.easyGap, accuracy: 0.0001)
        let once = d.layers[0].frame
        Critic.airOut(&d)
        XCTAssertEqual(d.layers[0].frame, once)
    }

    func testClicksPreferSmallPartsOverTheGround() {
        var d = brief()
        let ground = Layer.fill(.solid, colors: [.ink])
        let title = Layer.text("T", role: .title, frame: NRect(0.1, 0.1, 0.8, 0.2), font: "Didot", color: .paper)
        d.layers = [ground, title]
        XCTAssertEqual(CanvasHit.layer(at: 0.5, 0.2, in: d), title.id)
        XCTAssertEqual(CanvasHit.layer(at: 0.5, 0.8, in: d), ground.id)
        XCTAssertNil(CanvasHit.layer(at: 1.2, 0.5, in: d))
        d.layers[1].isVisible = false
        XCTAssertEqual(CanvasHit.layer(at: 0.5, 0.2, in: d), ground.id)
    }

    func testPlacementAndSizeStayOnTheCover() {
        let f = NRect(0.1, 0.4, 0.8, 0.2)
        for p in StudioPlacement.allCases {
            var g = f
            g.y = p.y(height: f.h)
            XCTAssertEqual(StudioPlacement.current(g), p)
        }
        for w in [0.05, 0.3, 0.8, 1.0] {
            let r = StudioPlacement.resized(f, width: w)
            XCTAssertEqual(r.w / r.h, f.w / f.h, accuracy: 0.001)
            XCTAssertGreaterThanOrEqual(r.x, -1e-9)
            XCTAssertLessThanOrEqual(r.maxX, 1 + 1e-9)
            XCTAssertLessThanOrEqual(r.maxY, 1 + 1e-9)
        }
    }

    func testSuggestedTextColorsCanBeRead() {
        for hex in ["04090C", "F1EBDD", "C0392B", "808080"] {
            let ground = RGBA(hex: hex)
            let c = StudioWords.textColors(palette: [RGBA(hex: "121212"), RGBA(hex: "E8562A"), RGBA(hex: "F1EBDD")], on: ground, minimum: 3)
            XCTAssertFalse(c.isEmpty)
            for x in c { XCTAssertGreaterThanOrEqual(x.contrast(with: ground), 3, hex) }
        }
    }
}

/// Pictures of the wall and the studio with real covers in them, written beside the style samples.
final class ScreenSampleRenderTests: XCTestCase {
    @MainActor
    private func shoot<V: View>(_ view: V, size: CGSize, settle: TimeInterval, to url: URL) throws {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(settle))
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
        window.orderOut(nil)
    }

    @MainActor
    func testRenderWallAndStudio() throws {
        guard let dir = ProcessInfo.processInfo.environment["COLOPHON_SAMPLES"] else { throw XCTSkip("COLOPHON_SAMPLES not set") }
        let out = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let model = EditorModel()
        model.document.book = BookInfo(title: "The Salt Orchard", subtitle: "A Novel", author: "Ines Valcourt", genre: .literary)
        func thumb(_ d: CoverDocument) -> CGImage? { CoverRenderer.shared.render(d, size: CGSize(width: 360, height: 576), quality: .preview) }
        func variations(_ c: [CoverRounds.Cover]) -> [Variation] { c.map { Variation(document: $0.document, thumbnail: thumb($0.document), label: $0.label) } }

        var one = variations(CoverRounds.first(base: model.document, seed: 12))
        one[2].favorite = true
        let fav = Variation(document: one[0].document, thumbnail: one[0].thumbnail, label: one[0].label)
        var two = [fav] + variations(CoverRounds.next(favorite: fav.document, kept: [one[2].document], locks: [.colors], seed: 6))
        two[3].favorite = true
        model.rounds = [CoverRound(covers: one, favoriteID: one[0].id), CoverRound(covers: two, favoriteID: fav.id)]
        model.roundIndex = 1
        model.wallLocks = [.colors, .fonts]
        model.screen = .variations
        try shoot(WallView().environment(model), size: CGSize(width: 1440, height: 850), settle: 3, to: out.appendingPathComponent("ui-wall.png"))
        try shoot(WallView().environment(model), size: CGSize(width: 1120, height: 690), settle: 2, to: out.appendingPathComponent("ui-wall-small.png"))

        model.adopt(fav)
        try shoot(StudioView().environment(model), size: CGSize(width: 1440, height: 850), settle: 14, to: out.appendingPathComponent("ui-studio.png"))
        try shoot(StudioView().environment(model), size: CGSize(width: 1120, height: 690), settle: 8, to: out.appendingPathComponent("ui-studio-small.png"))
        if var worn = model.document.textLayer(role: .title), let i = model.document.index(of: worn.id) {
            worn.frame = StudioPlacement.resized(worn.frame, width: worn.frame.w * 0.4)
            model.mutate { $0.layers[i] = worn }
        }
        try shoot(StudioView().environment(model), size: CGSize(width: 1440, height: 850), settle: 16, to: out.appendingPathComponent("ui-studio-advice.png"))
        model.undo()
        model.showColors = true
        model.matchCover(to: RGBA(hex: "1F6F8B"))
        try shoot(StudioView().environment(model), size: CGSize(width: 1440, height: 850), settle: 16, to: out.appendingPathComponent("ui-studio-colors.png"))
        try shoot(StudioView().environment(model), size: CGSize(width: 1120, height: 690), settle: 6, to: out.appendingPathComponent("ui-studio-colors-small.png"))
        model.dropVibe()
        model.showColors = false
        model.selection = nil
        try shoot(StudioView().environment(model), size: CGSize(width: 1440, height: 850), settle: 8, to: out.appendingPathComponent("ui-studio-parts.png"))
    }
}
