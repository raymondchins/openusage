import AppKit
import SwiftUI

/// The scroll container shared by the popover's three full-height screens (dashboard, Customize,
/// Settings). Each one fills the region the pinned footer leaves and keeps the native scroll edge
/// effect alive while hiding the scrollbar. `panelBars` (below) pins the top bar and footer over it.
///
/// The scroll edge effect (the system soft edge under the footer on macOS 27) needs the scroll view
/// to keep a vertical scroller, so indicators are not hidden the SwiftUI way (that removes the
/// scroller and kills the effect). `invisibleOverlayScroller()` instead keeps the overlay scroller
/// (which reserves no gutter) and just makes it invisible: effect intact, no visible bar.
///
/// Screen-specific modifiers — scroll position, edge-effect style, `onAppear`, reorder-frame
/// preferences — are applied by the caller on the returned view, since those differ per screen.
///
/// It also publishes its inner content's ideal height as a `ScrollContentHeightKey` preference so the
/// popover can auto-fit the window to its content (see `DashboardView`'s coordinated-morph resize). A
/// vertical `ScrollView` proposes `nil` height to its children, so the measured value is the content's
/// intrinsic height — invariant to the window/viewport height, which is what keeps the auto-fit from
/// feeding back on itself. The preference bubbles up past the `ScrollView` to the per-screen wrapper.
struct PopoverScrollView<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView(.vertical) {
            content
                .invisibleOverlayScroller()
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(key: ScrollContentHeightKey.self, value: proxy.size.height)
                    }
                )
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

/// The intrinsic height of a popover screen's scroll content, published by `PopoverScrollView` and
/// read per-screen in `DashboardView` to auto-fit the panel. One emitter per screen subtree, so the
/// reduce just carries the most recent non-zero measurement.
struct ScrollContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 { value = next }
    }
}

extension View {
    /// Sets `top` and `bottom` over a scrolling page of the panel. Content scrolls cleanly under the top
    /// bar, which hides it behind the panel's surface. Content under the bottom bar blurs behind it: from
    /// macOS 27 with the system's soft scroll edge effect, before it with an in-window frost. Nothing is
    /// drawn behind the bottom bar while nothing is under it, so the footer never sits on a smear of
    /// card text.
    func panelBars(@ViewBuilder top: () -> some View, @ViewBuilder bottom: () -> some View) -> some View {
        modifier(PanelBars(top: top(), bottom: bottom()))
    }
}

/// How much of the frost under the bottom bar shows (0…1), from how far content runs past the bottom
/// of the viewport. Full once `fullFrost` points are under the bar; 0 at the end of the content.
enum PanelFooterFrost {
    static let fullFrost: CGFloat = 12

    static func amount(contentHeight: CGFloat, bottomInset: CGFloat, containerHeight: CGFloat, offset: CGFloat) -> CGFloat {
        let below = contentHeight + bottomInset - containerHeight - offset
        return min(max(below / fullFrost, 0), 1)
    }
}

private struct PanelBars<Top: View, Bottom: View>: ViewModifier {
    let top: Top
    let bottom: Bottom
    @State private var underBottom: CGFloat = 0
    @Environment(\.popoverSurfaceTreatment) private var treatment

    func body(content: Content) -> some View {
        let barred = content
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                PanelFooterFrost.amount(
                    contentHeight: geometry.contentSize.height,
                    bottomInset: geometry.contentInsets.bottom,
                    containerHeight: geometry.containerSize.height,
                    offset: geometry.contentOffset.y
                )
            } action: { _, under in
                underBottom = under
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                top.background { PanelTopBarSurface(treatment: treatment) }
            }
        if #available(macOS 27, *) {
            barred
                .safeAreaBar(edge: .bottom, spacing: 0) { bottom }
                .scrollEdgeEffectStyle(.soft, for: .bottom)
                .scrollEdgeEffectHidden(true, for: underBottom > 0 ? .top : .vertical)
        } else {
            barred.safeAreaInset(edge: .bottom, spacing: 0) {
                bottom.background {
                    FooterFrost(opacity: underBottom, washed: treatment == .opaque)
                        .padding(.top, -FooterFrost.reach)
                }
            }
        }
    }
}

/// What the top bar hides scrolled content behind: the page's own opaque tray, so the edge under a
/// header is clean. Increase Transparency clears the tray, so the bar keeps its glass there instead.
private struct PanelTopBarSurface: View {
    let treatment: PopoverSurfaceTreatment

    var body: some View {
        switch treatment {
        case .opaque:
            Theme.traySurface
        case .translucent:
            Color.clear.barGlass()
        }
    }
}

/// The frosted glass behind the bottom bar before macOS 27: an in-window blur of what is under it,
/// washed halfway back to the tray's color (opaque panel only) so the material's tint barely shows. It
/// is full from the panel's edge to just short of the bar's top and fades out a little above it.
private struct FooterFrost: NSViewRepresentable {
    /// How far the frost reaches above the bar into the page.
    static let reach: CGFloat = 10

    let opacity: CGFloat
    let washed: Bool

    func makeNSView(context: Context) -> FrostView { FrostView() }

    func updateNSView(_ view: FrostView, context: Context) {
        view.alphaValue = opacity
        view.washed = washed
    }

    final class FrostView: NSView {
        private let blur = NSVisualEffectView()
        private let wash = CALayer()
        private let fade = CAGradientLayer()
        var washed = true {
            didSet { if washed != oldValue { needsLayout = true } }
        }

        init() {
            super.init(frame: .zero)
            blur.material = .menu
            blur.blendingMode = .withinWindow
            blur.state = .active
            addSubview(blur)
            wantsLayer = true
            wash.zPosition = 1
            layer?.addSublayer(wash)
            fade.colors = [NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
            fade.startPoint = CGPoint(x: 0.5, y: 0)
            fade.endPoint = CGPoint(x: 0.5, y: 1)
            layer?.mask = fade
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            needsLayout = true
        }

        override func layout() {
            super.layout()
            blur.frame = bounds
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            fade.frame = bounds
            wash.frame = bounds
            effectiveAppearance.performAsCurrentDrawingAppearance {
                wash.backgroundColor = washed ? Theme.trayNSColor.withAlphaComponent(0.5).cgColor : nil
            }
            let fadeLength = FooterFrost.reach + 4
            let solid = max(bounds.height - fadeLength, 0) / max(bounds.height, 1)
            fade.locations = [0, NSNumber(value: Double(solid)), 1]
            CATransaction.commit()
        }
    }
}
