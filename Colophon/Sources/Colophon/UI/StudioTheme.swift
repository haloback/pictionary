import SwiftUI

/// The dark room the wall and the studio share: near-black, pale ink, and one lime signal that marks
/// what's selected and the single main action.
enum StudioTheme {
    static let ground = RGBA(hex: "04090C").color
    static let panel = RGBA(hex: "091015").color
    static let slot = RGBA(hex: "111A1F").color
    static let ink = RGBA(hex: "EBEFF2").color
    static let ink2 = RGBA(hex: "BDC6CA").color
    static let muted = RGBA(hex: "89949A").color
    static let rule = RGBA(hex: "20282C").color
    static let rule2 = RGBA(hex: "30393F").color
    static let lime = RGBA(hex: "BCF053").color
    static let limeHi = RGBA(hex: "CCFC76").color
    static let limeInk = RGBA(hex: "0F1703").color
}

/// The one main action on a screen.
struct StudioPrimaryButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }

    private struct Face: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var enabled
        @State private var hover = false

        var body: some View {
            configuration.label
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(enabled ? StudioTheme.limeInk : StudioTheme.muted)
                .padding(.horizontal, 20)
                .frame(minHeight: 38)
                .background(enabled ? (hover ? StudioTheme.limeHi : StudioTheme.lime) : StudioTheme.slot, in: Capsule())
                .opacity(configuration.isPressed ? 0.8 : 1)
                .contentShape(Capsule())
                .onHover { hover = $0 }
        }
    }
}

/// Every other button: an outline.
struct StudioQuietButton: ButtonStyle {
    var selected = false
    var compact = false

    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, selected: selected, compact: compact) }

    private struct Face: View {
        let configuration: Configuration
        let selected: Bool
        let compact: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var hover = false

        var body: some View {
            configuration.label
                .font(.system(size: compact ? 12 : 13, weight: .medium))
                .lineLimit(1)
                .foregroundStyle(enabled ? StudioTheme.ink : StudioTheme.muted)
                .padding(.horizontal, compact ? 11 : 16)
                .frame(minHeight: compact ? 26 : 34)
                .background(hover && enabled ? StudioTheme.slot : Color.clear, in: Capsule())
                .overlay(Capsule().strokeBorder(selected ? StudioTheme.lime : StudioTheme.rule2, lineWidth: selected ? 1.5 : 1))
                .opacity(configuration.isPressed ? 0.7 : 1)
                .contentShape(Capsule())
                .onHover { hover = $0 }
        }
    }
}

/// A button that reads as text and underlines under the pointer.
struct StudioTextButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }

    private struct Face: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var enabled
        @State private var hover = false

        var body: some View {
            configuration.label
                .font(.system(size: 12, weight: .medium))
                .underline(hover && enabled)
                .foregroundStyle(enabled ? StudioTheme.ink : StudioTheme.muted)
                .opacity(configuration.isPressed ? 0.7 : 1)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
                .onHover { hover = $0 }
        }
    }
}

/// A few choices side by side; none is marked when the value is in between.
struct StudioSegments: View {
    let labels: [String]
    let selected: Int?
    let choose: (Int) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(labels.enumerated()), id: \.offset) { i, label in
                Button { choose(i) } label: {
                    Text(label)
                        .font(.system(size: 12, weight: selected == i ? .semibold : .regular))
                        .foregroundStyle(selected == i ? StudioTheme.ink : StudioTheme.ink2)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 28)
                        .overlay {
                            if selected == i { RoundedRectangle(cornerRadius: 4).strokeBorder(StudioTheme.lime, lineWidth: 1.5) }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected == i ? .isSelected : [])
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(StudioTheme.rule2))
    }
}

/// A cover picture, or a quiet slot while it is being drawn.
struct CoverImage: View {
    let image: CGImage?
    let width: CGFloat
    let aspect: CGFloat

    var body: some View {
        ZStack {
            Rectangle().fill(StudioTheme.slot)
            if let image {
                Image(decorative: image, scale: 1).resizable().interpolation(.high)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(width: max(1, width), height: max(1, width * aspect))
    }
}
