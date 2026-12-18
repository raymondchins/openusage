import SwiftUI

/// Shared chrome for the branded, off-screen share-card PNGs (`ShareCardView`, `TotalSpendShareCardView`):
/// the authored width, opaque tray background (an `ImageRenderer` has no window backdrop), forced
/// appearance, tooltip suppression (the tooltips' AppKit anchors rasterize as yellow boxes otherwise),
/// and the tinted watermark footer band. Callers supply just their header + body; wrapping them here keeps
/// every exported card one family and these settings in one place.
struct ShareCardChrome<Content: View>: View {
    let appearance: ColorScheme
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) { content }
                .padding(16)
            watermarkFooter
        }
        .frame(width: ShareCardView.width, alignment: .topLeading)
        .background(Theme.traySurface)
        .environment(\.colorScheme, appearance)
        .environment(\.hoverTooltipsDisabled, true)
    }

    /// Full-width tinted footer band signing the image: brand mark + name leading, quiet tagline trailing,
    /// fenced off the content by a hairline (upstream 4381761b).
    private var watermarkFooter: some View {
        HStack(spacing: 6) {
            ProviderIcon(source: .providerMark("openusage"), inset: 0)
                .frame(width: 16, height: 16)
            Text("OpenUsage")
                .font(.system(size: 13, weight: .semibold))
            Spacer(minLength: 8)
            Text("Monitor Your AI Subscriptions")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, minHeight: 40)
        .background(Theme.cardFill)
        .overlay(alignment: .top) { Rectangle().fill(.separator).frame(height: 0.5) }
    }
}
