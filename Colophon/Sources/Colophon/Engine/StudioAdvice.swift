import CoreGraphics
import Foundation

/// The art director's one suggestion: a single edit that measurably raises the score, in plain words.
struct StudioAdvice {
    let headline: String
    let reason: String
    /// Plain words for everything the edit touches.
    let changes: [String]
    let document: CoverDocument
    let report: CriticReport
    let from: Double
    /// The part of the cover worth looking at, or nil when the whole cover changes.
    let focus: NRect?

    /// Points gained and the scores as shown, so the numbers on screen always add up.
    var fromScore: Int { Int(from.rounded()) }
    var toScore: Int { Int(report.score.rounded()) }

    /// Slow (renders and judges several edits): call off the main thread. Nil when no edit helps enough.
    static func find(for doc: CoverDocument, stop: () -> Bool = { false }) -> StudioAdvice? {
        let o = AutoImprover.run(doc, target: 100, maxSteps: 1, stop: stop)
        guard o.report.score - o.start.score >= AutoImprover.minimumGain else { return nil }
        let solved = topSolved(before: o.start.issues, after: o.report.issues)
        let changes = whatChanged(from: doc, to: o.document)
        let part = partName(solved?.layerID, in: doc)
        var focus: NRect?
        if let id = solved?.layerID, let a = doc.layer(id)?.frame, let b = o.document.layer(id)?.frame, !changes.contains("the cover's colors") {
            focus = union(a, b)
        }
        return StudioAdvice(headline: headline(solved?.kind, part: part),
                            reason: solved?.message ?? "A small change that reads better on a store page.",
                            changes: changes, document: o.document, report: o.report, from: o.start.score, focus: focus)
    }

    /// The costliest complaint the edit takes care of.
    static func topSolved(before: [CriticIssue], after: [CriticIssue]) -> CriticIssue? {
        func gain(_ i: CriticIssue) -> Double {
            i.penalty - (after.first { $0.kind == i.kind && $0.layerID == i.layerID }?.penalty ?? 0)
        }
        return before.filter { gain($0) > 0.5 }.max { gain($0) < gain($1) }
    }

    static func partName(_ id: UUID?, in doc: CoverDocument) -> String {
        guard let l = doc.layer(id) else { return "cover" }
        if let t = l.textContent { return t.role == .author ? "author name" : t.role == .custom ? "text" : t.role.label.lowercased() }
        return l.imageContent != nil ? "photo" : l.name.lowercased()
    }

    static func headline(_ kind: CriticIssue.Kind?, part: String) -> String {
        let what: String
        switch kind {
        case .legibility: what = "make the \(part) easier to read"
        case .patchy: what = "clean up the \(part) so it reads"
        case .busyGround: what = "lift the \(part) off its background"
        case .prominence: what = "make the title bigger"
        case .thumbnail: what = "make the \(part) hold up at small sizes"
        case .margin: what = "bring the \(part) in from the edge"
        case .collision: what = "stop the \(part) overlapping"
        case .face: what = "move the \(part) off the face"
        case .photoText: what = "move the \(part) off the words in the photo"
        case .photo: what = "change the light in the photo"
        case .hierarchy: what = "let the title lead"
        case .attention: what = "draw the eye to the title"
        case nil: what = "make one small change"
        }
        return "The art director would \(what)"
    }

    static func whatChanged(from a: CoverDocument, to b: CoverDocument) -> [String] {
        var out: [String] = []
        if a.palette != b.palette { out.append("the cover's colors") }
        for l in a.layers {
            guard let n = b.layer(l.id), n != l else { continue }
            let part = "the " + partName(l.id, in: a)
            let word: String
            if l.textContent != nil {
                if n.frame.w != l.frame.w || n.frame.h != l.frame.h {
                    word = part + "'s size"
                } else if n.frame != l.frame {
                    word = part + "'s position"
                } else if n.shadow != l.shadow {
                    word = part + "'s shadow"
                } else if a.palette == b.palette {
                    word = part + "'s look"
                } else { continue }
            } else if l.imageContent != nil {
                word = "the photo's light"
            } else { continue }
            if !out.contains(word) { out.append(word) }
        }
        if b.layers.count > a.layers.count { out.append("a soft backing behind the words") }
        return out
    }

    static func union(_ a: NRect, _ b: NRect) -> NRect {
        let x = min(a.x, b.x), y = min(a.y, b.y)
        return NRect(x, y, max(a.maxX, b.maxX) - x, max(a.maxY, b.maxY) - y)
    }
}

/// Which part of the cover a click means.
enum CanvasHit {
    /// Topmost visible part under the point, preferring things smaller than the whole cover and unlocked ones.
    static func layer(at x: Double, _ y: Double, in doc: CoverDocument) -> UUID? {
        guard x >= 0, x <= 1, y >= 0, y <= 1 else { return nil }
        let hits = doc.layers.reversed().filter { $0.isVisible && $0.frame.contains(x, y) }
        return (hits.first { $0.frame.area < 0.85 && !$0.isLocked } ?? hits.first { !$0.isLocked } ?? hits.first)?.id
    }
}

/// Size and position in the studio's plain terms.
enum StudioPlacement: String, CaseIterable, Identifiable {
    case high = "High", middle = "Middle", low = "Low"
    var id: String { rawValue }

    static let margin = 0.07

    func y(height: Double) -> Double {
        switch self {
        case .high: return min(StudioPlacement.margin, max(0, 1 - height))
        case .middle: return (1 - height) / 2
        case .low: return max(0, 1 - StudioPlacement.margin - height)
        }
    }

    /// Where a frame sits now, or nil when it's in between.
    static func current(_ f: NRect) -> StudioPlacement? {
        allCases.first { abs($0.y(height: f.h) - f.y) < 0.015 }
    }

    /// The frame scaled about its center to a new width, kept on the cover. Type grows and shrinks with it.
    static func resized(_ f: NRect, width: Double) -> NRect {
        guard f.w > 0, f.h > 0 else { return f }
        let k = min(max(0.02, width) / f.w, 0.96 / f.h, 1 / f.w)
        let w = f.w * k, h = f.h * k
        return NRect(min(max(0, f.midX - w / 2), 1 - w), min(max(0, f.midY - h / 2), 1 - h), w, h)
    }
}
