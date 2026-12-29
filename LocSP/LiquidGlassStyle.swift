import SwiftUI
import UIKit

// MARK: - iOS Liquid Glass Surface Primitives (Xcode 16.4 / iOS 17+ compatible)

/// Subtle adaptive veil placed via `.background { ... }` inside translucent iOS sheets
/// (`.presentationBackground(.ultraThinMaterial)`). Never proposes fixed width, avoiding any layout overflow.
struct IOSLiquidGlassSheetVeil: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        ZStack {
            Color(UIColor.systemGroupedBackground)
                .opacity(isDark ? 0.28 : 0.30)

            LinearGradient(
                colors: [
                    Color.white.opacity(isDark ? 0.06 : 0.34),
                    Color.clear,
                    Color.black.opacity(isDark ? 0.12 : 0.02)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea()
    }
}

enum IOSGlassLevel {
    /// Floating crystal lens over live content (Apple Maps dock, floating search bar, floating pills).
    case floating
    /// Elevated crystal grouped card inside a translucent iOS Settings sheet.
    case groupedCard
    /// Recessed translucent track or input field inside a glass surface.
    case inset
}

/// Core Apple iOS 26-inspired Liquid Glass optical lens modifier:
/// translucent blur material + top meniscus sheen + dual-specular 45° refraction rim + soft elevation shadow.
struct IOSLiquidGlassModifier<S: InsettableShape>: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    let shape: S
    let level: IOSGlassLevel
    let tint: Color?

    func body(content: Content) -> some View {
        let isDark = colorScheme == .dark

        content
            .background {
                ZStack {
                    switch level {
                    case .floating:
                        shape.fill(.regularMaterial)
                        shape.fill(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(isDark ? 0.16 : 0.62),
                                    Color.white.opacity(isDark ? 0.03 : 0.16),
                                    Color.clear
                                ],
                                startPoint: .top,
                                endPoint: .center
                            )
                        )
                    case .groupedCard:
                        shape.fill(.thinMaterial)
                        shape.fill(
                            Color.white.opacity(isDark ? 0.065 : 0.58)
                        )
                        shape.fill(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(isDark ? 0.11 : 0.45),
                                    Color.clear
                                ],
                                startPoint: .top,
                                endPoint: .center
                            )
                        )
                    case .inset:
                        shape.fill(
                            isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.055)
                        )
                    }

                    if let tint {
                        shape.fill(
                            tint.opacity(
                                level == .inset
                                    ? (isDark ? 0.18 : 0.11)
                                    : (isDark ? 0.14 : 0.09)
                            )
                        )
                    }
                }
            }
            .overlay {
                if level == .inset {
                    shape.strokeBorder(
                        isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.08),
                        lineWidth: 0.75
                    )
                } else {
                    // Dual-specular 45° glass rim: bright upper-left catchlight + subtle lower-right refraction
                    shape.strokeBorder(
                        LinearGradient(
                            stops: [
                                .init(
                                    color: (tint ?? Color.white).opacity(isDark ? 0.48 : 0.92),
                                    location: 0.0
                                ),
                                .init(
                                    color: Color.white.opacity(isDark ? 0.12 : 0.30),
                                    location: 0.28
                                ),
                                .init(
                                    color: Color.white.opacity(isDark ? 0.05 : 0.14),
                                    location: 0.72
                                ),
                                .init(
                                    color: (tint ?? Color.white).opacity(isDark ? 0.28 : 0.62),
                                    location: 1.0
                                )
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: level == .floating ? 1.0 : 0.85
                    )
                }
            }
            .clipShape(shape)
            .shadow(
                color: Color.black.opacity(
                    level == .floating
                        ? (isDark ? 0.38 : 0.14)
                        : (level == .groupedCard ? (isDark ? 0.22 : 0.06) : 0)
                ),
                radius: level == .floating ? 18 : (level == .groupedCard ? 10 : 0),
                x: 0,
                y: level == .floating ? 8 : (level == .groupedCard ? 4 : 0)
            )
    }
}

extension View {
    func iosLiquidGlass(
        cornerRadius: CGFloat = 26,
        level: IOSGlassLevel = .floating,
        tint: Color? = nil
    ) -> some View {
        modifier(
            IOSLiquidGlassModifier(
                shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
                level: level,
                tint: tint
            )
        )
    }

    func iosLiquidGlassCapsule(
        level: IOSGlassLevel = .floating,
        tint: Color? = nil
    ) -> some View {
        modifier(
            IOSLiquidGlassModifier(
                shape: Capsule(style: .continuous),
                level: level,
                tint: tint
            )
        )
    }

    func iosLiquidGlassCircle(
        level: IOSGlassLevel = .floating,
        tint: Color? = nil
    ) -> some View {
        modifier(
            IOSLiquidGlassModifier(
                shape: Circle(),
                level: level,
                tint: tint
            )
        )
    }

    func iosLiquidGlassInput() -> some View {
        self
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .iosLiquidGlass(cornerRadius: 14, level: .inset)
    }
}

// MARK: - iOS Grouped Settings Typography & Dividers

struct IOSLiquidGlassSectionLabel: View {
    let title: String

    var body: some View {
        Text(title.uppercased())
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct IOSLiquidGlassSectionFooter: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct IOSLiquidGlassRowDivider: View {
    @Environment(\.colorScheme) private var colorScheme
    var leadingInset: CGFloat = 16

    var body: some View {
        Rectangle()
            .fill(colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.08))
            .frame(height: 0.5)
            .padding(.leading, leadingInset)
    }
}

// MARK: - iOS Settings Squircle Icon, Status Dot & Pill Badge

struct IOSLiquidGlassSettingsIcon: View {
    let systemImage: String
    let tint: Color
    var size: CGFloat = 30

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
        Image(systemName: systemImage)
            .font(.system(size: size * 0.48, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background {
                ZStack {
                    shape.fill(
                        LinearGradient(
                            colors: [tint.opacity(0.92), tint],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    shape.fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.32), Color.clear],
                            startPoint: .top,
                            endPoint: .center
                        )
                    )
                }
            }
            .overlay {
                shape.strokeBorder(Color.white.opacity(0.30), lineWidth: 0.5)
            }
    }
}

struct IOSLiquidGlassStatusDot: View {
    var color: Color
    var isAnimating: Bool = false
    var size: CGFloat = 10

    var body: some View {
        ZStack {
            if isAnimating {
                ProgressView()
                    .controlSize(.small)
                    .tint(color)
                    .frame(width: size + 8, height: size + 8)
            } else {
                Circle()
                    .fill(color.opacity(0.24))
                    .frame(width: size + 7, height: size + 7)
                Circle()
                    .fill(color)
                    .frame(width: size, height: size)
                    .overlay(
                        Circle()
                            .fill(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.55), Color.clear],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                    )
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.45), lineWidth: 0.6))
            }
        }
    }
}

struct IOSLiquidGlassPillBadge: View {
    @Environment(\.colorScheme) private var colorScheme
    let text: String
    let tint: Color

    var body: some View {
        let isDark = colorScheme == .dark
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tint)
            .lineLimit(1)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                Capsule(style: .continuous)
                    .fill(tint.opacity(isDark ? 0.22 : 0.13))
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(tint.opacity(isDark ? 0.36 : 0.24), lineWidth: 0.6)
            )
    }
}

// MARK: - iOS 26 Sliding Liquid Glass Segmented Control

struct IOSLiquidGlassSegmentedControl<Option: Hashable & Identifiable>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var thumbNamespace

    let options: [Option]
    @Binding var selection: Option
    let label: (Option) -> String

    var body: some View {
        let isDark = colorScheme == .dark

        HStack(spacing: 3) {
            ForEach(options) { option in
                let isSelected = (selection == option)
                Button {
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.80)) {
                        selection = option
                    }
                } label: {
                    Text(label(option))
                        .font(.footnote.weight(isSelected ? .semibold : .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                        .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .padding(.horizontal, 6)
                        .background {
                            if isSelected {
                                Capsule(style: .continuous)
                                    .fill(isDark ? Color.white.opacity(0.22) : Color.white.opacity(0.92))
                                    .overlay(
                                        Capsule(style: .continuous)
                                            .fill(
                                                LinearGradient(
                                                    colors: [
                                                        Color.white.opacity(isDark ? 0.22 : 0.65),
                                                        Color.clear
                                                    ],
                                                    startPoint: .top,
                                                    endPoint: .bottom
                                                )
                                            )
                                    )
                                    .overlay(
                                        Capsule(style: .continuous)
                                            .strokeBorder(
                                                Color.white.opacity(isDark ? 0.36 : 0.90),
                                                lineWidth: 0.75
                                            )
                                    )
                                    .shadow(
                                        color: Color.black.opacity(isDark ? 0.28 : 0.10),
                                        radius: 5,
                                        y: 2
                                    )
                                    .matchedGeometryEffect(id: "iosLiquidThumb", in: thumbNamespace)
                            }
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3.5)
        .iosLiquidGlassCapsule(level: .inset)
    }
}

// MARK: - iOS 26 Tactile Capsule Liquid Glass Button Styles

struct IOSLiquidGlassPrimaryButtonStyle: ButtonStyle {
    var tint: Color = .blue

    func makeBody(configuration: Configuration) -> some View {
        BodyView(configuration: configuration, tint: tint)
    }

    private struct BodyView: View {
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.colorScheme) private var colorScheme
        let configuration: Configuration
        let tint: Color

        var body: some View {
            let shape = Capsule(style: .continuous)

            configuration.label
                .foregroundStyle(Color.white)
                .background {
                    ZStack {
                        shape.fill(tint)
                        shape.fill(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(configuration.isPressed ? 0.40 : 0.28),
                                    Color.white.opacity(0.04),
                                    Color.black.opacity(0.08)
                                ],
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
                        lineWidth: 0.9
                    )
                }
                .clipShape(shape)
                .shadow(
                    color: tint.opacity(isEnabled ? (colorScheme == .dark ? 0.36 : 0.26) : 0),
                    radius: 10,
                    x: 0,
                    y: 4
                )
                .opacity(isEnabled ? 1.0 : 0.42)
                .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
                .animation(.spring(response: 0.24, dampingFraction: 0.74), value: configuration.isPressed)
        }
    }
}

struct IOSLiquidGlassSecondaryButtonStyle: ButtonStyle {
    var tint: Color? = nil

    func makeBody(configuration: Configuration) -> some View {
        BodyView(configuration: configuration, tint: tint)
    }

    private struct BodyView: View {
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.colorScheme) private var colorScheme
        let configuration: Configuration
        let tint: Color?

        var body: some View {
            let shape = Capsule(style: .continuous)
            let isDark = colorScheme == .dark

            configuration.label
                .foregroundStyle(tint ?? Color.primary)
                .background {
                    ZStack {
                        shape.fill(.thinMaterial)
                        shape.fill(
                            Color.white.opacity(
                                configuration.isPressed
                                    ? (isDark ? 0.18 : 0.72)
                                    : (isDark ? 0.08 : 0.52)
                            )
                        )
                        if let tint {
                            shape.fill(tint.opacity(isDark ? 0.18 : 0.11))
                        }
                    }
                }
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [
                                (tint ?? Color.white).opacity(isDark ? 0.42 : 0.85),
                                (tint ?? Color.white).opacity(isDark ? 0.14 : 0.28)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.85
                    )
                }
                .clipShape(shape)
                .opacity(isEnabled ? 1.0 : 0.45)
                .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
                .animation(.spring(response: 0.24, dampingFraction: 0.74), value: configuration.isPressed)
        }
    }
}
