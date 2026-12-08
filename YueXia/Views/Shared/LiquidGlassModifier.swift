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
    @ViewBuilder
    func liquidGlassCapsule(interactive: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.glassEffect(interactive ? .regular.interactive() : .regular, in: Capsule())
        } else {
            fallbackCapsule
        }
        #else
        fallbackCapsule
        #endif
    }

    @ViewBuilder
    func liquidGlassCircle(interactive: Bool = true) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.glassEffect(interactive ? .regular.interactive() : .regular, in: Circle())
        } else {
            fallbackCircle
        }
        #else
        fallbackCircle
        #endif
    }

    @ViewBuilder
    func liquidGlassCard(cornerRadius: CGFloat = 24) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            fallbackCard(cornerRadius: cornerRadius)
        }
        #else
        fallbackCard(cornerRadius: cornerRadius)
        #endif
    }

    @ViewBuilder
    func liquidGlassDarkCard(cornerRadius: CGFloat = 24) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.glassEffect(
                .regular.tint(.black.opacity(0.16)),
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
        } else {
            fallbackDarkCard(cornerRadius: cornerRadius)
        }
        #else
        fallbackDarkCard(cornerRadius: cornerRadius)
        #endif
    }

    @ViewBuilder
    func liquidGlassBottomDock(topRadius: CGFloat = 24) -> some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: topRadius,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: 0,
            topTrailingRadius: topRadius,
            style: .continuous
        )
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular, in: shape)
        } else {
            fallbackBottomDock(shape: shape)
        }
        #else
        fallbackBottomDock(shape: shape)
        #endif
    }

    @ViewBuilder
    func liquidGlassTopBar() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular, in: Rectangle())
        } else {
            fallbackTopBar
        }
        #else
        fallbackTopBar
        #endif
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
            if prominent {
                self.buttonStyle(.borderedProminent)
            } else {
                self.buttonStyle(.bordered)
            }
        }
        #else
        if prominent {
            self.buttonStyle(.borderedProminent)
        } else {
            self.buttonStyle(.bordered)
        }
        #endif
    }

    private var fallbackCapsule: some View {
        modifier(
            FallbackGlassSurfaceModifier(
                shape: Capsule(),
                darkTopOpacity: 0.24,
                darkBottomOpacity: 0.06,
                shadowRadius: 8,
                shadowY: 3
            )
        )
    }

    private var fallbackCircle: some View {
        modifier(
            FallbackGlassSurfaceModifier(
                shape: Circle(),
                darkTopOpacity: 0.26,
                darkBottomOpacity: 0.06,
                shadowRadius: 6,
                shadowY: 2
            )
        )
    }

    private func fallbackCard(cornerRadius: CGFloat) -> some View {
        modifier(
            FallbackGlassSurfaceModifier(
                shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
                darkTopOpacity: 0.18,
                darkBottomOpacity: 0.06,
                shadowRadius: 0,
                shadowY: 0
            )
        )
    }

    private func fallbackDarkCard(cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return self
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
    }

    private func fallbackBottomDock(shape: UnevenRoundedRectangle) -> some View {
        modifier(
            FallbackGlassSurfaceModifier(
                shape: shape,
                darkTopOpacity: 0.24,
                darkBottomOpacity: 0.0,
                shadowRadius: 0,
                shadowY: 0
            )
        )
    }

    private var fallbackTopBar: some View {
        self
            .background(.ultraThinMaterial)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(height: 0.5)
            }
    }
}

private struct FallbackGlassSurfaceModifier<S: Shape>: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    let shape: S
    let darkTopOpacity: Double
    let darkBottomOpacity: Double
    let shadowRadius: CGFloat
    let shadowY: CGFloat

    func body(content: Content) -> some View {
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
    }
}
