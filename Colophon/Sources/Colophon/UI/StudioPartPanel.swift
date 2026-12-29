import SwiftUI

/// The controls for whatever was clicked, and nothing else. With nothing selected it lists the parts.
struct PartPanel: View {
    @Environment(EditorModel.self) private var model
    let maxHeight: CGFloat

    var body: some View {
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
        }
        .frame(maxHeight: maxHeight, alignment: .top)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let l = model.selectedLayer {
                LayerControls(layer: model.layerBinding(l.id)).id(l.id)
            } else if model.showColors {
                ColorMoodPanel(tileWidth: maxHeight < 620 ? 84 : 112)
            } else {
                PartsList()
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(StudioTheme.panel, in: RoundedRectangle(cornerRadius: 6))
    }
}

/// Every part of the cover by name, for the ones that are hard to click.
private struct PartsList: View {
    @Environment(EditorModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("On this cover").font(.system(size: 20)).padding(.bottom, 8)
            ForEach(Array(model.document.layers.reversed())) { l in
                Button { model.selection = l.id } label: {
                    HStack(spacing: 10) {
                        Image(systemName: l.kindSymbol).frame(width: 18).foregroundStyle(StudioTheme.muted)
                        Text(l.textContent.map { $0.text.replacingOccurrences(of: "\n", with: " ") } ?? l.name)
                            .font(.system(size: 13)).lineLimit(1)
                        Spacer(minLength: 4)
                        if !l.isVisible { Text("Hidden").font(.system(size: 12)).foregroundStyle(StudioTheme.muted) }
                    }
                    .frame(minHeight: 30)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// Pick one color and the whole cover follows; then choose how strongly.
private struct ColorMoodPanel: View {
    @Environment(EditorModel.self) private var model
    let tileWidth: CGFloat

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Colors").font(.system(size: 20))
            Spacer()
            Button { model.showColors = false } label: { Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).frame(width: 24, height: 24) }
                .buttonStyle(StudioTextButton())
                .help("Show every part of the cover")
                .accessibilityLabel("Close")
        }
        VStack(alignment: .leading, spacing: 10) {
            Text("Pick one color. The whole cover follows.").font(.system(size: 13)).foregroundStyle(StudioTheme.ink2)
            HStack(spacing: 8) {
                ForEach(starters, id: \.self) { swatch($0) }
                ColorPicker("Any color", selection: Binding(get: { (model.vibeColor ?? starters.first ?? .ink).color },
                                                            set: { model.matchCover(to: RGBA(color: $0)) }), supportsOpacity: false)
                    .labelsHidden()
                    .help("Pick any color")
            }
        }
        if model.vibeColor != nil, model.vibesFit {
            Grid(horizontalSpacing: 12, verticalSpacing: 14) {
                GridRow { mood(.moody); mood(.bold) }
                GridRow { mood(.soft); mood(.contrast) }
            }
            .frame(maxWidth: .infinity)
            .opacity(model.isFindingVibes && !model.vibeLooks.isEmpty ? 0.5 : 1)
            if model.currentVibe != nil {
                Button("Go back to the first colors") { model.dropVibe() }.buttonStyle(StudioTextButton())
            }
        }
    }

    /// The choices stay put while a mood is on, instead of following the new colors around.
    private var starters: [RGBA] { model.vibeStarters }

    private func swatch(_ c: RGBA) -> some View {
        let on = c == model.vibeColor && model.vibesFit
        return Button { model.matchCover(to: c) } label: {
            RoundedRectangle(cornerRadius: 4).fill(c.color)
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(StudioTheme.rule2))
                .frame(maxWidth: .infinity, minHeight: 30, maxHeight: 30)
                .overlay { if on { RoundedRectangle(cornerRadius: 6).strokeBorder(StudioTheme.lime, lineWidth: 1.5).padding(-3) } }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Color \(c.hex)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func mood(_ v: ColorVibe) -> some View {
        let look = model.vibeLooks.first { $0.vibe == v }
        let on = look != nil && model.currentVibe == v
        return Button { if let look { model.chooseVibe(look) } } label: { tile(v.rawValue, look?.image, on: on) }
            .buttonStyle(.plain)
            .disabled(look == nil)
            .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func tile(_ name: String, _ image: CGImage?, on: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            CoverImage(image: image, width: tileWidth, aspect: CGFloat(model.document.canvas.aspect))
                .overlay { if on { Rectangle().strokeBorder(StudioTheme.lime, lineWidth: 2).padding(-4) } }
            Text(name).font(.system(size: 12, weight: on ? .semibold : .regular)).foregroundStyle(on ? StudioTheme.ink : StudioTheme.ink2)
        }
        .padding(4)
        .contentShape(Rectangle())
    }
}

private struct LayerControls: View {
    @Environment(EditorModel.self) private var model
    @Binding var layer: Layer

    private var name: String {
        if let t = layer.textContent { return t.role == .author ? "Author" : t.role == .custom ? "Text" : t.role.label }
        return layer.name
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(name).font(.system(size: 20)).lineLimit(1)
            Spacer()
            Button { model.selection = nil } label: { Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).frame(width: 24, height: 24) }
                .buttonStyle(StudioTextButton())
                .help("Show every part of the cover")
                .accessibilityLabel("Close")
        }
        if layer.isLocked {
            Text("This part is locked, so it can't change.").font(.system(size: 13)).foregroundStyle(StudioTheme.ink2)
            Button("Unlock it") { layer.isLocked = false }.buttonStyle(StudioQuietButton())
        } else {
            switch layer.content {
            case .text: TextControls(layer: $layer)
            case .image: PhotoControls(layer: $layer)
            default: ColorControls(layer: $layer)
            }
            if layer.frame.area < 0.85 && layer.textContent == nil {
                SizeControl(layer: $layer)
                PositionControl(layer: $layer)
            }
        }
        footer
    }

    private var footer: some View {
        HStack {
            Button("More controls") { model.editorFace = .hand }
                .help("Open the full editor with this part selected")
            Spacer()
            Button(layer.isVisible ? "Hide it" : "Show it") { layer.isVisible.toggle() }
                .disabled(layer.isLocked)
        }
        .buttonStyle(StudioTextButton())
        .padding(.top, 2)
    }
}

/// A control's name on the left and its value in plain words on the right.
private struct ControlHead: View {
    let title: String
    var value: String = ""

    var body: some View {
        HStack {
            Text(title).font(.system(size: 13, weight: .medium))
            Spacer()
            Text(value).font(.system(size: 12)).foregroundStyle(StudioTheme.ink2).lineLimit(1)
        }
    }
}

private struct PlainSlider: View {
    let title: String
    let words: String
    @Binding var value: Double
    let range: ClosedRange<Double>

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ControlHead(title: title, value: words)
            Slider(value: $value, in: range).controlSize(.small).tint(StudioTheme.ink).accessibilityLabel(title)
        }
    }
}

private struct SizeControl: View {
    @Binding var layer: Layer

    private var words: String {
        let w = layer.frame.w
        return w >= 0.8 ? "Fills the width" : "\(Int((w * 100).rounded()))% of the width"
    }

    var body: some View {
        PlainSlider(title: "Size", words: words, value: Binding(
            get: { min(1, max(0.05, layer.frame.w)) },
            set: { w in
                let old = layer.frame
                let new = StudioPlacement.resized(old, width: w)
                layer.frame = new
                // Type with a fixed size scales along with its box.
                if let t = layer.textContent, !t.autoFit, old.h > 0 { layer.textContent?.fontSize = t.fontSize * new.h / old.h }
            }), range: 0.05...1)
    }
}

private struct PositionControl: View {
    @Binding var layer: Layer

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ControlHead(title: "Position", value: "Or drag it on the cover")
            HStack {
                StudioSegments(labels: StudioPlacement.allCases.map(\.rawValue),
                               selected: StudioPlacement.current(layer.frame).flatMap { StudioPlacement.allCases.firstIndex(of: $0) }) { i in
                    layer.frame.y = StudioPlacement.allCases[i].y(height: layer.frame.h)
                }
                Spacer(minLength: 6)
                if layer.textContent != nil { alignment }
            }
        }
    }

    private var alignment: some View {
        HStack(spacing: 2) {
            ForEach(TextAlign.allCases) { a in
                let on = layer.textContent?.alignment == a
                Button { layer.textContent?.alignment = a } label: {
                    Image(systemName: a == .left ? "text.alignleft" : a == .center ? "text.aligncenter" : "text.alignright")
                        .font(.system(size: 12))
                        .foregroundStyle(on ? StudioTheme.ink : StudioTheme.muted)
                        .frame(width: 28, height: 28)
                        .overlay { if on { RoundedRectangle(cornerRadius: 4).strokeBorder(StudioTheme.lime, lineWidth: 1.5) } }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(a == .left ? "Line up on the left" : a == .center ? "Center the lines" : "Line up on the right")
                .accessibilityLabel(a == .left ? "Left" : a == .center ? "Center" : "Right")
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}

// MARK: Words

private struct TextControls: View {
    @Environment(EditorModel.self) private var model
    @Binding var layer: Layer
    @State private var draft: String?
    @State private var showFonts = false

    private var text: TextContent { layer.textContent ?? TextContent(text: "") }
    private var oneLine: String { text.text.replacingOccurrences(of: "\n", with: " ") }

    var body: some View {
        words
        SizeControl(layer: $layer)
        typefaces
        colors
        PositionControl(layer: $layer)
    }

    // The words belong to the brief, so the title changes there too and later rounds use it.
    @ViewBuilder
    private var words: some View {
        if let d = draft {
            VStack(alignment: .leading, spacing: 8) {
                TextField("Words", text: Binding(get: { d }, set: { draft = $0 }))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(commit)
                HStack {
                    Button("Save the words", action: commit)
                        .buttonStyle(StudioQuietButton(compact: true))
                        .disabled(d.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button("Cancel") { draft = nil }.buttonStyle(StudioTextButton())
                }
            }
        } else {
            HStack(spacing: 10) {
                Text(oneLine).font(.system(size: 13)).foregroundStyle(StudioTheme.ink2).lineLimit(1)
                Spacer(minLength: 4)
                Button("Edit the words") { draft = oneLine }.buttonStyle(StudioTextButton()).fixedSize()
            }
        }
    }

    private func commit() {
        guard let d = draft?.trimmingCharacters(in: .whitespaces), !d.isEmpty else { return }
        draft = nil
        guard d != oneLine else { return }
        var b = model.document.book
        let id = layer.id
        switch text.role {
        case .title: b.title = d
        case .author: b.author = d
        case .subtitle: b.subtitle = d
        case .series: b.series = d
        case .tagline: b.tagline = d
        case .custom: break
        }
        if b != model.document.book { model.updateBook(b) }
        // Text of its own, or a line the brief doesn't drive.
        if let now = model.document.layer(id)?.textContent?.text, now.replacingOccurrences(of: "\n", with: " ") != d {
            layer.textContent?.text = text.role == .title ? TitleBreaker.auto(d, stacked: text.text.contains("\n")) : d
        }
    }

    // MARK: Typeface

    private var choices: [String] {
        let title = text.role == .title
        let pool = GenreStyle.of(model.document.book.genre).treatments.map { title ? $0.titleFont : $0.authorFont }
        var out: [String] = []
        for f in pool where !out.contains(f) { out.append(f) }
        out = Array(out.prefix(3))
        if !out.contains(text.fontName) { out.insert(text.fontName, at: 0) }
        return Array(out.prefix(3))
    }

    private var typefaces: some View {
        VStack(alignment: .leading, spacing: 8) {
            ControlHead(title: "Typeface", value: StudioWords.typeface(text.fontName))
            VStack(spacing: 2) {
                ForEach(choices, id: \.self) { f in fontRow(f) }
            }
            Button("See more typefaces") { showFonts = true }
                .buttonStyle(StudioTextButton())
                .sheet(isPresented: $showFonts) {
                    FontBrowserSheet(sample: text.text) { name in
                        if let data = FontLibrary.shared.fontData(postScriptName: name) {
                            model.mutate { d in d.fonts[name] = data }
                        }
                        layer.textContent?.fontName = name
                    }
                }
        }
    }

    private func fontRow(_ f: String) -> some View {
        let on = f == text.fontName
        return Button { layer.textContent?.fontName = f } label: {
            HStack(spacing: 8) {
                Text(oneLine.isEmpty ? "Your words" : oneLine)
                    .font(.custom(f, size: 19))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(on ? "In use" : StudioWords.typeface(f)).font(.system(size: 12)).foregroundStyle(StudioTheme.ink2).fixedSize()
            }
            .padding(.horizontal, 10)
            .frame(height: 38)
            .background(on ? StudioTheme.slot : Color.clear, in: RoundedRectangle(cornerRadius: 4))
            .overlay { if on { RoundedRectangle(cornerRadius: 4).strokeBorder(StudioTheme.lime, lineWidth: 1.5) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(FontCatalog.displayName(f))
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: Color

    private var ground: RGBA {
        guard let bg = model.insightBackground else { return model.document.background }
        return PixelSampler.stats(bg, region: layer.frame).mean
    }

    private var hasFinish: Bool { text.texture != .none || text.gradientTo != nil || text.style.isActive }

    private func setColor(_ c: RGBA) {
        layer.textContent?.color = c
    }

    private var colors: some View {
        let back = ground
        let picks = StudioWords.textColors(palette: model.document.palette, on: back, minimum: text.role.minimumContrast)
        let contrast = text.color.contrast(with: back)
        return VStack(alignment: .leading, spacing: 8) {
            ControlHead(title: "Color", value: contrast >= text.role.minimumContrast ? "Easy to read here" : "Hard to read here")
            HStack(spacing: 8) {
                ForEach(Array(picks.enumerated()), id: \.offset) { _, c in colorChip(c, back) }
                ColorPicker("Any color", selection: Binding(get: { text.color.color }, set: { setColor(RGBA(color: $0)) }), supportsOpacity: false)
                    .labelsHidden()
                    .help("Pick any color")
            }
            if hasFinish {
                HStack {
                    Text("A finish covers part of the color.").font(.system(size: 12)).foregroundStyle(StudioTheme.muted)
                    Spacer(minLength: 4)
                    Button("Remove it") {
                        guard var t = layer.textContent else { return }
                        t.texture = .none
                        t.gradientTo = nil
                        t.style = TextStyle()
                        layer.textContent = t
                    }
                    .buttonStyle(StudioTextButton())
                    .fixedSize()
                }
            }
        }
    }

    private func colorChip(_ c: RGBA, _ back: RGBA) -> some View {
        let on = c == text.color
        return Button { setColor(c) } label: {
            Text(String(oneLine.split(separator: " ").max { $0.count < $1.count }?.prefix(2) ?? "Aa"))
                .font(.custom(text.fontName, size: 16))
                .foregroundStyle(c.color)
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 32)
                .background(back.withAlpha(1).color, in: RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(StudioTheme.rule2))
                .overlay { if on { RoundedRectangle(cornerRadius: 6).strokeBorder(StudioTheme.lime, lineWidth: 1.5).padding(-3) } }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Color \(c.hex)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Plain words and safe choices for type.
enum StudioWords {
    static func typeface(_ font: String) -> String {
        guard let mood = FontCatalog.curated.first(where: { $0.id == font })?.mood else { return "" }
        switch mood {
        case .fantasy: return "Storybook"
        case .horror: return "Scarier"
        case .scifi: return "Futuristic"
        case .deco: return "Vintage"
        case .brush: return "Handmade"
        case .didone: return "Dressy"
        case .oldstyle: return "Bookish"
        case .slab: return "Sturdy"
        case .sans: return "Modern"
        case .condensed: return "Tough"
        case .script: return "Handwritten"
        case .display: return "Decorative"
        }
    }

    /// Up to four colors from the cover that can be read on this ground.
    static func textColors(palette: [RGBA], on ground: RGBA, minimum: Double) -> [RGBA] {
        let p = PaletteRoles(palette)
        let wanted = [p.light, p.dark, p.accent, p.accent.withLightness(0.78), p.accent.withLightness(0.28), RGBA.nearWhite, RGBA.nearBlack]
        var out: [RGBA] = []
        for c in wanted where c.contrast(with: ground) >= minimum && !out.contains(where: { $0.distance(to: c) < 12 }) { out.append(c) }
        if out.isEmpty { out = [ColorAdvisor.bestText(on: ground, candidates: [], minimum: minimum)] }
        return Array(out.prefix(4))
    }
}

// MARK: Pictures and color

private struct PhotoControls: View {
    @Binding var layer: Layer

    private func content(_ path: WritableKeyPath<ImageContent, Double>) -> Binding<Double> {
        Binding(get: { layer.imageContent?[keyPath: path] ?? 0 }, set: { v in
            guard var ic = layer.imageContent else { return }
            ic[keyPath: path] = v
            layer.imageContent = ic
        })
    }

    private func word(_ v: Double, _ low: String, _ middle: String, _ high: String) -> String {
        v < -0.05 ? low : v > 0.05 ? high : middle
    }

    var body: some View {
        let ic = layer.imageContent
        PlainSlider(title: "Closer", words: (ic?.zoom ?? 1) <= 1.02 ? "Whole picture" : "\(String(format: "%.1f", ic?.zoom ?? 1)) times closer", value: content(\.zoom), range: 1...4)
        PlainSlider(title: "Slide sideways", words: "", value: content(\.focusX), range: 0...1)
        PlainSlider(title: "Slide up and down", words: "", value: content(\.focusY), range: 0...1)
        PlainSlider(title: "Light", words: word(layer.adjust.exposure, "Darker", "As taken", "Brighter"), value: $layer.adjust.exposure, range: -1...1)
        PlainSlider(title: "Color strength", words: word(layer.adjust.saturation, "Quieter", "As taken", "Stronger"), value: $layer.adjust.saturation, range: -1...1)
        Button("Flip it") {
            guard var ic = layer.imageContent else { return }
            ic.flipped.toggle()
            layer.imageContent = ic
        }
        .buttonStyle(StudioQuietButton(compact: true))
    }
}

private struct ColorControls: View {
    @Binding var layer: Layer

    private struct Well: Identifiable {
        let id: Int
        let color: RGBA
        let set: (RGBA) -> Void
    }

    private var wells: [Well] {
        switch layer.content {
        case .fill(let f):
            return f.colors.indices.map { i in
                Well(id: i, color: f.colors[i]) { c in
                    guard var x = layer.fillContent, x.colors.indices.contains(i) else { return }
                    x.colors[i] = c
                    layer.fillContent = x
                }
            }
        case .shape(let s):
            var out: [Well] = []
            if let c = s.fill { out.append(Well(id: 0, color: c) { v in layer.shapeContent?.fill = v }) }
            if let c = s.stroke { out.append(Well(id: 1, color: c) { v in layer.shapeContent?.stroke = v }) }
            return out
        case .decor(let x):
            return [Well(id: 0, color: x.color) { v in layer.decorContent?.color = v }]
        case .illustration(let x):
            return [Well(id: 0, color: x.color) { v in layer.illustrationContent?.color = v }]
        default:
            return []
        }
    }

    var body: some View {
        let all = wells
        if !all.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ControlHead(title: all.count == 1 ? "Color" : "Colors")
                HStack(spacing: 8) {
                    ForEach(all) { w in
                        ColorPicker("Color \(w.id + 1)", selection: Binding(get: { w.color.color }, set: { w.set(RGBA(color: $0)) }))
                            .labelsHidden()
                    }
                }
            }
        }
        PlainSlider(title: "Strength", words: "\(Int((layer.opacity * 100).rounded()))%", value: $layer.opacity, range: 0...1)
    }
}
