import SwiftUI
import WeiBeiCore

private func topBarPill(width: CGFloat, height: CGFloat, opacity: Double, visible: Bool) -> some View {
    Capsule(style: .continuous).fill(WeiBeiTheme.ink.opacity(opacity))
        .frame(width: width, height: height).opacity(visible ? 1 : 0)
        .allowsHitTesting(false).accessibilityHidden(true)
}

struct WeiBeiTopBarButton: View {
    static let width: CGFloat = 34, height: CGFloat = 28, hoverInset: CGFloat = 2

    let id: String
    let systemImage: String
    let help: String
    var isSelected = false
    var usesGroupHover = false
    var isGroupHovered = false
    var onHoverChanged: ((Bool) -> Void)? = nil
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.weiBeiTextScale) private var textScale
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovering = false

    private var isHovered: Bool { isEnabled && (usesGroupHover ? isGroupHovered : hovering) }

    var body: some View {
        let pillW = (Self.width - Self.hoverInset * 2) * textScale, pillH = (Self.height - Self.hoverInset * 2) * textScale
        let isDark = colorScheme == .dark
        Button {
            WeiBeiLog.workspace.notice("code=toolbar_action control=\(id, privacy: .public) source=button")
            action()
        } label: {
            Image(systemName: systemImage).symbolRenderingMode(.monochrome).symbolVariant(.none)
                .weiBeiText(14, weight: .medium).foregroundStyle(iconColor)
                .frame(width: Self.width * textScale, height: Self.height * textScale).contentShape(Rectangle())
        }
        .buttonStyle(WeiBeiTopBarPressStyle(reduceMotion: reduceMotion))
        .background {
            topBarPill(width: pillW, height: pillH, opacity: isDark ? 0.16 : 0.09, visible: isSelected && isEnabled)
                .animation(reduceMotion ? nil : WeiBeiMotion.feedback, value: isSelected)
            if !usesGroupHover {
                topBarPill(width: pillW, height: pillH, opacity: isDark ? 0.10 : 0.06, visible: isHovered)
                    .animation(reduceMotion ? nil : WeiBeiMotion.hover, value: isHovered)
            }
        }
        .onHover {
            let next = isEnabled && $0
            hovering = next
            onHoverChanged?(next)
        }
        .onChange(of: isEnabled) { _, enabled in
            guard !enabled else { return }
            hovering = false
            onHoverChanged?(false)
        }
        .help(help).accessibilityLabel(Text(help)).accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var iconColor: Color {
        if !isEnabled { return WeiBeiTheme.secondaryInk.opacity(0.4) }
        return isSelected ? WeiBeiTheme.accent : WeiBeiTheme.ink.opacity(isHovered ? 1 : 0.85)
    }
}

struct WeiBeiToolbarGroupBackground: View {
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        let isDark = colorScheme == .dark
        Capsule().fill(WeiBeiTheme.paperRaised.opacity(isDark ? 0.65 : 0.55))
            .overlay { Capsule().strokeBorder(WeiBeiTheme.ink.opacity(isDark ? 0.18 : 0.10), lineWidth: 0.5) }
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct WeiBeiSegmentedControl: View {
    struct Segment: Identifiable {
        let id, systemImage, help: String
        let isSelected: Bool
        let action: () -> Void
    }

    let segments: [Segment]
    @State private var hoveredIndex: Int?
    @State private var restingIndex = 0
    @Environment(\.weiBeiTextScale) private var textScale
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let segW = WeiBeiTopBarButton.width * textScale, h = WeiBeiTopBarButton.height * textScale
        let inset = WeiBeiTopBarButton.hoverInset * textScale
        HStack(spacing: 0) {
            ForEach(Array(segments.enumerated()), id: \.element.id) { index, segment in
                WeiBeiTopBarButton(
                    id: segment.id, systemImage: segment.systemImage, help: segment.help,
                    isSelected: segment.isSelected, usesGroupHover: true, isGroupHovered: hoveredIndex == index,
                    onHoverChanged: { hovering in
                        if hovering { (hoveredIndex, restingIndex) = (index, index) }
                        else if hoveredIndex == index { hoveredIndex = nil }
                    },
                    action: segment.action
                )
            }
        }
        .frame(height: h)
        .background(alignment: .leading) {
            topBarPill(width: segW - inset * 2, height: h - inset * 2, opacity: colorScheme == .dark ? 0.10 : 0.06, visible: hoveredIndex != nil)
                .offset(x: inset + CGFloat(hoveredIndex ?? restingIndex) * segW)
                .animation(reduceMotion ? nil : WeiBeiMotion.hover, value: hoveredIndex)
        }
        .background { WeiBeiToolbarGroupBackground() }
        .accessibilityElement(children: .contain)
    }
}

private struct WeiBeiTopBarPressStyle: ButtonStyle {
    let reduceMotion: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(reduceMotion ? nil : WeiBeiMotion.press, value: configuration.isPressed)
    }
}
