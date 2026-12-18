import AppKit
import SwiftUI

extension View {
    /// Fills a row's placeholder shapes with quiet grey and sweeps a slow shimmer across them; Reduce
    /// Motion (and the app's reduce-animations setting) stops the sweep. Ported from upstream's Skeleton.
    func skeleton() -> some View {
        foregroundStyle(SkeletonMetricRow.fill).modifier(Shimmer())
    }
}

/// A metric row's label, bar and readings as grey capsules in the row's own layout, shown until the
/// provider's first reading lands. Bounded rows keep the label → meter → reading stack; text rows keep
/// the label ⟷ value line, so the card doesn't jump when real data replaces them.
struct SkeletonMetricRow: View {
    let isBounded: Bool
    let density: DensitySetting

    static let fill = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.086) : NSColor(white: 0, alpha: 0.075)
    })

    var body: some View {
        Group {
            if isBounded {
                VStack(alignment: .leading, spacing: density.rowInnerSpacing + 3) {
                    Capsule().frame(width: 72, height: 8)
                    Capsule().frame(height: density.meterHeight)
                    HStack {
                        Capsule().frame(width: 48, height: 7)
                        Spacer(minLength: 8)
                        Capsule().frame(width: 64, height: 7)
                    }
                }
            } else {
                HStack {
                    Capsule().frame(width: 64, height: 8)
                    Spacer(minLength: 12)
                    Capsule().frame(width: 44, height: 8)
                }
                .frame(height: density.supportingPointSize + 4)
            }
        }
        .skeleton()
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement()
        .accessibilityLabel("Waiting for Usage")
    }
}

private struct Shimmer: ViewModifier {
    @Environment(\.reduceAnimations) private var reduceAnimations
    @State private var progress: CGFloat = 0

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceAnimations {
            content
        } else {
            content
                .mask {
                    GeometryReader { proxy in
                        // Three widths wide with a dim band in the middle, which starts and ends off the row.
                        LinearGradient(
                            stops: [
                                .init(color: .black, location: 0.35),
                                .init(color: .black.opacity(0.4), location: 0.5),
                                .init(color: .black, location: 0.65),
                            ],
                            startPoint: .leading, endPoint: .trailing
                        )
                        .frame(width: proxy.size.width * 3, height: proxy.size.height)
                        .offset(x: proxy.size.width * (2 * progress - 2))
                    }
                }
                .onAppear {
                    withAnimation(.linear(duration: 1.6).repeatForever(autoreverses: false)) { progress = 1 }
                }
        }
    }
}
