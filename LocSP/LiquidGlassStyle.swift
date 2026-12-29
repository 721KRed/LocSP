import SwiftUI

// MARK: - Ambient Liquid Glass Backdrop

/// Adaptive luminous mesh/orb canvas used behind settings and diagnostic sheets
/// so translucent Liquid Glass cards visibly refract light in both Light and Dark Mode.
struct LiquidGlassBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            LinearGradient(
                colors: colorScheme == .dark
                    ? [
                        Color(red: 0.04, green: 0.06, blue: 0.11),
                        Color(red: 0.06, green: 0.10, blue: 0.17),
                        Color(red: 0.04, green: 0.07, blue: 0.12)
                    ]
                    : [
                        Color(red: 0.91, green: 0.95, blue: 0.99),
                        Color(red: 0.95, green: 0.97, blue: 1.00),
                        Color(red: 0.89, green: 0.94, blue: 0.98)
                    ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            Color.cyan.opacity(colorScheme == .dark ? 0.24 : 0.22),
                            Color.clear
                        ],
                        center: .center,
                        startRadius: 10,
                        endRadius: 230
                    )
                )
                .frame(width: 440, height: 440)
                .offset(x: -130, y: -250)
                .blur(radius: 18)

            Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            Color.blue.opacity(colorScheme == .dark ? 0.26 : 0.18),
                            Color.clear
                        ],
                        center: .center,
                        startRadius: 10,
                        endRadius: 240
                    )
                )
                .frame(width: 460, height: 460)
                .offset(x: 150, y: -40)
                .blur(radius: 24)

            Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            Color.indigo.opacity(colorScheme == .dark ? 0.20 : 0.14),
                            Color.clear
                        ],
                        center: .center,
                        startRadius: 10,
                        endRadius: 220
                    )
                )
                .frame(width: 420, height: 420)
                .offset(x: -90, y: 310)
                .blur(radius: 22)
        }
        .ignoresSafeArea()
    }
}

// MARK: - Core Liquid Glass Surface Modifiers

struct LiquidGlassSurfaceModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    var cornerRadius: CGFloat
    var tint: Color?
    var elevation: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let isDark = colorScheme == .dark

        content
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)

                    shape.fill(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(isDark ? 0.14 : 0.56),
                                Color.white.opacity(isDark ? 0.03 : 0.14),
                                Color.clear
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )

                    if let tint {
                        shape.fill(
                            LinearGradient(
                                colors: [
                                    tint.opacity(isDark ? 0.18 : 0.13),
                                    tint.opacity(isDark ? 0.05 : 0.03)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    }
                }
            }
            .overlay {
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            (tint ?? Color.white).opacity(isDark ? 0.45 : 0.85),
                            Color.white.opacity(isDark ? 0.14 : 0.35),
                            (tint ?? Color.white).opacity(isDark ? 0.22 : 0.25)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.0
                )
            }
            .clipShape(shape)
            .shadow(
                color: Color.black.opacity(isDark ? 0.36 : 0.10),
                radius: elevation,
                x: 0,
                y: elevation * 0.45
            )
    }
}

struct LiquidGlassCapsuleModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    var tint: Color?
    var elevation: CGFloat

    func body(content: Content) -> some View {
        let shape = Capsule(style: .continuous)
        let isDark = colorScheme == .dark

        content
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)

                    shape.fill(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(isDark ? 0.16 : 0.60),
                                Color.white.opacity(isDark ? 0.02 : 0.12)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                    if let tint {
                        shape.fill(tint.opacity(isDark ? 0.20 : 0.14))
                    }
                }
            }
            .overlay {
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            (tint ?? Color.white).opacity(isDark ? 0.50 : 0.85),
                            Color.white.opacity(isDark ? 0.14 : 0.35),
                            (tint ?? Color.white).opacity(isDark ? 0.22 : 0.25)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.0
                )
            }
            .clipShape(shape)
            .shadow(
                color: Color.black.opacity(isDark ? 0.32 : 0.09),
                radius: elevation,
                x: 0,
                y: elevation * 0.4
            )
    }
}

struct LiquidGlassInputModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let isDark = colorScheme == .dark
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)

        content
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background {
                shape.fill(isDark ? Color.white.opacity(0.07) : Color.white.opacity(0.55))
            }
            .overlay {
                shape.strokeBorder(
                    isDark ? Color.white.opacity(0.18) : Color.black.opacity(0.09),
                    lineWidth: 1
                )
            }
    }
}

extension View {
    func liquidGlassSurface(
        cornerRadius: CGFloat = 22,
        tint: Color? = nil,
        elevation: CGFloat = 14
    ) -> some View {
        modifier(LiquidGlassSurfaceModifier(cornerRadius: cornerRadius, tint: tint, elevation: elevation))
    }

    func liquidGlassCapsule(
        tint: Color? = nil,
        elevation: CGFloat = 10
    ) -> some View {
        modifier(LiquidGlassCapsuleModifier(tint: tint, elevation: elevation))
    }

    func liquidGlassInput() -> some View {
        modifier(LiquidGlassInputModifier())
    }
}

// MARK: - Reusable Liquid Glass UI Primitives

struct LiquidGlassDivider: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Rectangle()
            .fill(
                LinearGradient(
                    colors: [
                        Color.clear,
                        (colorScheme == .dark ? Color.white : Color.black).opacity(colorScheme == .dark ? 0.16 : 0.09),
                        Color.clear
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
            .frame(height: 1)
    }
}

struct LiquidGlassStatusOrb: View {
    var color: Color
    var isAnimating: Bool = false
    var size: CGFloat = 11

    var body: some View {
        ZStack {
            if isAnimating {
                ProgressView()
                    .controlSize(.small)
                    .tint(color)
                    .frame(width: size + 8, height: size + 8)
            } else {
                Circle()
                    .fill(color.opacity(0.28))
                    .frame(width: size + 8, height: size + 8)
                    .blur(radius: 1.5)
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color.white.opacity(0.75), color],
                            center: .topLeading,
                            startRadius: 0.5,
                            endRadius: size
                        )
                    )
                    .frame(width: size, height: size)
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.45), lineWidth: 0.75))
            }
        }
    }
}

struct LiquidGlassIconBadge: View {
    @Environment(\.colorScheme) private var colorScheme
    var systemImage: String
    var tint: Color = .accentColor
    var size: CGFloat = 34

    var body: some View {
        let isDark = colorScheme == .dark
        let shape = RoundedRectangle(cornerRadius: size * 0.30, style: .continuous)

        Image(systemName: systemImage)
            .font(.system(size: size * 0.45, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background {
                ZStack {
                    shape.fill(tint.opacity(isDark ? 0.22 : 0.14))
                    shape.fill(
                        LinearGradient(
                            colors: [Color.white.opacity(isDark ? 0.20 : 0.55), Color.clear],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                }
            }
            .overlay {
                shape.strokeBorder(tint.opacity(isDark ? 0.42 : 0.30), lineWidth: 0.9)
            }
    }
}

struct LiquidGlassSectionHeader: View {
    var title: String
    var subtitle: String? = nil
    var systemImage: String
    var tint: Color = .accentColor

    var body: some View {
        HStack(spacing: 10) {
            LiquidGlassIconBadge(systemImage: systemImage, tint: tint, size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
    }
}

struct LiquidGlassBadgePill: View {
    @Environment(\.colorScheme) private var colorScheme
    var text: String
    var tint: Color

    var body: some View {
        let isDark = colorScheme == .dark
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                Capsule(style: .continuous)
                    .fill(tint.opacity(isDark ? 0.22 : 0.13))
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(tint.opacity(isDark ? 0.45 : 0.30), lineWidth: 0.8)
            )
    }
}

// MARK: - Tactile Liquid Glass Button Styles

struct LiquidGlassProminentButtonStyle: ButtonStyle {
    var tint: Color = .blue
    var cornerRadius: CGFloat = 15

    func makeBody(configuration: Configuration) -> some View {
        BodyView(configuration: configuration, tint: tint, cornerRadius: cornerRadius)
    }

    private struct BodyView: View {
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.colorScheme) private var colorScheme
        let configuration: Configuration
        let tint: Color
        let cornerRadius: CGFloat

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

            configuration.label
                .foregroundStyle(.white)
                .background {
                    ZStack {
                        shape.fill(
                            LinearGradient(
                                colors: [tint.opacity(0.95), tint.opacity(0.78)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        shape.fill(
                            LinearGradient(
                                colors: [Color.white.opacity(0.32), Color.white.opacity(0.04), Color.clear],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    }
                }
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.55), Color.white.opacity(0.14)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
                }
                .clipShape(shape)
                .shadow(
                    color: tint.opacity(isEnabled ? (colorScheme == .dark ? 0.38 : 0.28) : 0),
                    radius: 10,
                    x: 0,
                    y: 4
                )
                .opacity(isEnabled ? (configuration.isPressed ? 0.88 : 1.0) : 0.42)
                .scaleEffect(configuration.isPressed ? 0.975 : 1.0)
                .animation(.spring(response: 0.24, dampingFraction: 0.72), value: configuration.isPressed)
        }
    }
}

struct LiquidGlassSecondaryButtonStyle: ButtonStyle {
    var tint: Color? = nil
    var cornerRadius: CGFloat = 14

    func makeBody(configuration: Configuration) -> some View {
        BodyView(configuration: configuration, tint: tint, cornerRadius: cornerRadius)
    }

    private struct BodyView: View {
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.colorScheme) private var colorScheme
        let configuration: Configuration
        let tint: Color?
        let cornerRadius: CGFloat

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            let isDark = colorScheme == .dark

            configuration.label
                .foregroundStyle(tint ?? Color.primary)
                .background {
                    ZStack {
                        shape.fill(.thinMaterial)
                        shape.fill(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(isDark ? 0.14 : 0.55),
                                    Color.white.opacity(isDark ? 0.03 : 0.14)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        if let tint {
                            shape.fill(tint.opacity(isDark ? 0.16 : 0.10))
                        }
                    }
                }
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [
                                (tint ?? Color.white).opacity(isDark ? 0.40 : 0.70),
                                (tint ?? Color.white).opacity(isDark ? 0.16 : 0.22)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
                }
                .clipShape(shape)
                .opacity(isEnabled ? (configuration.isPressed ? 0.84 : 1.0) : 0.45)
                .scaleEffect(configuration.isPressed ? 0.975 : 1.0)
                .animation(.spring(response: 0.24, dampingFraction: 0.72), value: configuration.isPressed)
        }
    }
}

struct LiquidGlassSegmentedControl<Option: Hashable & Identifiable>: View {
    @Environment(\.colorScheme) private var colorScheme

    let options: [Option]
    @Binding var selection: Option
    let label: (Option) -> String
    var tint: Color = .blue

    var body: some View {
        let isDark = colorScheme == .dark

        HStack(spacing: 4) {
            ForEach(options) { option in
                let isSelected = (selection == option)
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                        selection = option
                    }
                } label: {
                    Text(label(option))
                        .font(.caption.weight(isSelected ? .semibold : .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .foregroundStyle(isSelected ? Color.white : Color.primary.opacity(0.82))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .padding(.horizontal, 6)
                        .background {
                            if isSelected {
                                Capsule(style: .continuous)
                                    .fill(
                                        LinearGradient(
                                            colors: [tint.opacity(0.95), tint.opacity(0.75)],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        )
                                    )
                                    .overlay(
                                        Capsule(style: .continuous)
                                            .strokeBorder(Color.white.opacity(0.45), lineWidth: 0.8)
                                    )
                                    .shadow(color: tint.opacity(0.32), radius: 6, y: 2)
                            }
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background {
            Capsule(style: .continuous)
                .fill(isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.06))
        }
        .overlay {
            Capsule(style: .continuous)
                .strokeBorder(
                    isDark ? Color.white.opacity(0.14) : Color.white.opacity(0.65),
                    lineWidth: 0.8
                )
        }
    }
}
