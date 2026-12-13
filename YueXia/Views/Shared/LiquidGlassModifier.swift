import SwiftUI

struct LiquidGlassGroup<Content: View>: View {
    @ViewBuilder let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            GlassEffectContainer {
                content
            }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

extension View {
    func liquidGlassCapsule(interactive: Bool = false) -> some View {
        modifier(
            LiquidGlassSurfaceModifier(
                shape: Capsule(),
                interactive: interactive,
                fallbackStyle: .surface(darkTopOpacity: 0.24, darkBottomOpacity: 0.06, shadowRadius: 8, shadowY: 3)
            )
        )
    }

    func liquidGlassCircle(interactive: Bool = true) -> some View {
        modifier(
            LiquidGlassSurfaceModifier(
                shape: Circle(),
                interactive: interactive,
                fallbackStyle: .surface(darkTopOpacity: 0.26, darkBottomOpacity: 0.06, shadowRadius: 6, shadowY: 2)
            )
        )
    }

    func liquidGlassCard(cornerRadius: CGFloat = 24) -> some View {
        modifier(
            LiquidGlassSurfaceModifier(
                shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
                fallbackStyle: .surface(darkTopOpacity: 0.18, darkBottomOpacity: 0.06, shadowRadius: 0, shadowY: 0)
            )
        )
    }

    func liquidGlassDarkCard(cornerRadius: CGFloat = 24) -> some View {
        modifier(
            LiquidGlassSurfaceModifier(
                shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
                tint: .black.opacity(0.16),
                fallbackStyle: .darkCard
            )
        )
    }

    func liquidGlassBottomDock(topRadius: CGFloat = 24) -> some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: topRadius,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: 0,
            topTrailingRadius: topRadius,
            style: .continuous
        )
        return modifier(
            LiquidGlassSurfaceModifier(
                shape: shape,
                fallbackStyle: .surface(darkTopOpacity: 0.24, darkBottomOpacity: 0.0, shadowRadius: 0, shadowY: 0)
            )
        )
    }

    func liquidGlassTopBar() -> some View {
        modifier(
            LiquidGlassSurfaceModifier(
                shape: Rectangle(),
                fallbackStyle: .topBar
            )
        )
    }

    func liquidGlassClearSurface<S: Shape>(
        in shape: S,
        materialOpacity: Double = 0.48,
        strokeOpacity: Double = 0.28,
        strokeWidth: CGFloat = 0.6
    ) -> some View {
        modifier(
            LiquidGlassClearSurfaceModifier(
                shape: shape,
                materialOpacity: materialOpacity,
                strokeOpacity: strokeOpacity,
                strokeWidth: strokeWidth
            )
        )
    }

    @ViewBuilder
    func liquidGlassButton(prominent: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            if prominent {
                self.buttonStyle(.glassProminent)
            } else {
                self.buttonStyle(.glass)
            }
        } else {
            fallbackButtonStyle(prominent: prominent)
        }
        #else
        fallbackButtonStyle(prominent: prominent)
        #endif
    }

    @ViewBuilder
    private func fallbackButtonStyle(prominent: Bool) -> some View {
        if prominent {
            self.buttonStyle(.borderedProminent)
        } else {
            self.buttonStyle(.bordered)
        }
    }
}

private enum LiquidGlassFallbackStyle {
    case surface(darkTopOpacity: Double, darkBottomOpacity: Double, shadowRadius: CGFloat, shadowY: CGFloat)
    case darkCard
    case topBar
}

private struct LiquidGlassSurfaceModifier<S: Shape>: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    let shape: S
    var interactive: Bool = false
    var tint: Color? = nil
    let fallbackStyle: LiquidGlassFallbackStyle

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            if let tint {
                content.glassEffect(
                    interactive ? .regular.tint(tint).interactive() : .regular.tint(tint),
                    in: shape
                )
            } else {
                content.glassEffect(
                    interactive ? .regular.interactive() : .regular,
                    in: shape
                )
            }
        } else {
            fallbackBody(content)
        }
        #else
        fallbackBody(content)
        #endif
    }

    @ViewBuilder
    private func fallbackBody(_ content: Content) -> some View {
        switch fallbackStyle {
        case .surface(let darkTopOpacity, let darkBottomOpacity, let shadowRadius, let shadowY):
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay {
                    if colorScheme == .light {
                        shape.stroke(Color.black.opacity(0.08), lineWidth: 0.8)
                    } else {
                        shape.stroke(
                            LinearGradient(
                                colors: [.white.opacity(darkTopOpacity), .white.opacity(darkBottomOpacity)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.8
                        )
                    }
                }
                .shadow(
                    color: shadowRadius > 0 ? .black.opacity(colorScheme == .light ? 0.08 : 0.20) : .clear,
                    radius: shadowRadius,
                    y: shadowY
                )

        case .darkCard:
            content
                .background {
                    shape
                        .fill(.ultraThinMaterial)
                        .overlay(shape.fill(Color.black.opacity(0.28)))
                }
                .overlay(
                    shape.stroke(
                        LinearGradient(
                            colors: [.white.opacity(0.16), .white.opacity(0.05)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.8
                    )
                )

        case .topBar:
            content
                .background(.ultraThinMaterial)
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(Color.primary.opacity(0.08))
                        .frame(height: 0.5)
                }
        }
    }
}

private struct LiquidGlassClearSurfaceModifier<S: Shape>: ViewModifier {
    let shape: S
    let materialOpacity: Double
    let strokeOpacity: Double
    let strokeWidth: CGFloat

    func body(content: Content) -> some View {
        let base = content
            .background {
                shape.fill(.ultraThinMaterial).opacity(materialOpacity)
            }
            .overlay(
                shape.stroke(Color.white.opacity(strokeOpacity), lineWidth: strokeWidth)
            )

        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            base
                .glassEffect(.clear, in: shape)
                .clipShape(shape)
                .contentShape(shape)
        } else {
            base
                .clipShape(shape)
                .contentShape(shape)
        }
        #else
        base
            .clipShape(shape)
            .contentShape(shape)
        #endif
    }
}

// MARK: - Unified Circular Action Buttons

struct GlassCloseButton: View {
    var size: CGFloat = 44
    var foregroundColor: Color? = nil
    var accessibilityLabel: String = "关闭"
    var inToolbar: Bool = false
    let action: () -> Void

    private var iconFontSize: CGFloat { size == 44 ? 17 : max(14, size * 0.39) }

    var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            if inToolbar {
                Button(action: action) {
                    Image(systemName: "xmark")
                        .font(.system(size: iconFontSize, weight: .semibold))
                        .foregroundStyle(foregroundColor ?? .primary)
                }
                .accessibilityLabel(accessibilityLabel)
            } else {
                Button(action: action) {
                    Image(systemName: "xmark")
                        .font(.system(size: iconFontSize, weight: .semibold))
                        .foregroundStyle(foregroundColor ?? .primary)
                        .frame(width: size, height: size)
                        .contentShape(Circle())
                        .liquidGlassCircle(interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(accessibilityLabel)
            }
        } else {
            fallbackButton
        }
        #else
        fallbackButton
        #endif
    }

    private var fallbackButton: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: iconFontSize, weight: .semibold))
                .foregroundStyle(foregroundColor ?? .primary)
                .frame(width: size, height: size)
                .contentShape(Circle())
                .liquidGlassCircle(interactive: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
    }
}

struct GlassSaveButton: View {
    @Environment(\.isEnabled) private var isEnabled

    var size: CGFloat = 44
    var accessibilityLabel: String = "保存"
    var inToolbar: Bool = false
    let action: () -> Void

    private var iconFontSize: CGFloat { size == 44 ? 17 : max(14, size * 0.39) }

    var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            if inToolbar {
                Button(action: action) {
                    Image(systemName: "checkmark")
                        .font(.system(size: iconFontSize, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.circle)
                .tint(.green)
                .accessibilityLabel(accessibilityLabel)
            } else {
                Button(action: action) {
                    Image(systemName: "checkmark")
                        .font(.system(size: iconFontSize, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: size, height: size)
                        .contentShape(Circle())
                        .glassEffect(.regular.tint(.green).interactive(), in: Circle())
                }
                .buttonStyle(.plain)
                .opacity(isEnabled ? 1.0 : 0.45)
                .accessibilityLabel(accessibilityLabel)
            }
        } else {
            fallbackButton
        }
        #else
        fallbackButton
        #endif
    }

    private var fallbackButton: some View {
        Button(action: action) {
            Image(systemName: "checkmark")
                .font(.system(size: iconFontSize, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(Color.green, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1.0 : 0.45)
        .accessibilityLabel(accessibilityLabel)
    }
}

struct GlassDeleteButton: View {
    @Environment(\.isEnabled) private var isEnabled

    var size: CGFloat = 44
    var accessibilityLabel: String = "删除"
    var inToolbar: Bool = false
    let action: () -> Void

    private var iconFontSize: CGFloat { size == 44 ? 17 : max(14, size * 0.39) }

    var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            if inToolbar {
                Button(action: action) {
                    Image(systemName: "trash")
                        .font(.system(size: iconFontSize, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.circle)
                .tint(.red)
                .accessibilityLabel(accessibilityLabel)
            } else {
                Button(action: action) {
                    Image(systemName: "trash")
                        .font(.system(size: iconFontSize, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: size, height: size)
                        .contentShape(Circle())
                        .glassEffect(.regular.tint(.red).interactive(), in: Circle())
                }
                .buttonStyle(.plain)
                .opacity(isEnabled ? 1.0 : 0.45)
                .accessibilityLabel(accessibilityLabel)
            }
        } else {
            fallbackButton
        }
        #else
        fallbackButton
        #endif
    }

    private var fallbackButton: some View {
        Button(action: action) {
            Image(systemName: "trash")
                .font(.system(size: iconFontSize, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(Color.red, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1.0 : 0.45)
        .accessibilityLabel(accessibilityLabel)
    }
}
