import SwiftUI

enum Studio {
    static let canvas = adaptive(0xF3F5F7, 0x17191D)
    static let surface = adaptive(0xFFFFFF, 0x22252A)
    static let inset = adaptive(0xF5F7F8, 0x191C20)
    static let accent = adaptive(0x00786D, 0x62E2CB)
    static let actionText = adaptive(0xFFFFFF, 0x0D302D)

    private static func adaptive(_ light: Int, _ dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(rgb >> 16) / 255,
                           green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        })
    }
}

extension View {
    func studioPanel(padding: CGFloat = 20) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Studio.surface, in: shape)
            .overlay(shape.strokeBorder(.primary.opacity(0.07)))
            .shadow(color: .black.opacity(0.035), radius: 6, y: 2)
    }
}

struct SectionTitle: View {
    let title: String
    let icon: String

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: icon).foregroundStyle(Studio.accent).accessibilityHidden(true)
            Text(title)
        }
        .font(.system(size: 16, weight: .semibold))
        .accessibilityAddTraits(.isHeader)
    }
}

struct StudioEditor: View {
    @Binding var text: String
    let hint: String
    var isScript = false
    @FocusState private var focused: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        TextEditor(text: $text)
            .scrollContentBackground(.hidden)
            .focused($focused)
            .accessibilityLabel(hint)
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text(hint).foregroundStyle(.secondary).padding(.leading, 5)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .font(.system(size: isScript ? 17 : 14))
            .lineSpacing(isScript ? 7 : 4)
            .padding(.horizontal, isScript ? 0 : 8).padding(.vertical, 10)
            .background(isScript ? Color.clear : Studio.inset, in: shape)
            .overlay {
                if !isScript {
                    shape.strokeBorder(focused ? Studio.accent : .primary.opacity(0.08))
                }
            }
    }
}

struct StudioActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .padding(.horizontal, 18).frame(height: 40)
            .foregroundStyle(Studio.actionText)
            .background(Studio.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .opacity(!enabled ? 0.42 : configuration.isPressed ? 0.72 : 1)
    }
}
