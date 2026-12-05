import SwiftUI

struct FullscreenImageViewer: View {
    /// Build 96 (Detail #17): the viewer pages over EVERY artwork
    /// the caller hands it — backdrop first (the art actually on
    /// screen when the hero is tapped), poster second — with the
    /// title as a caption and a Share action for the visible
    /// image. The single-URL form stays for callers that have
    /// only one image (the series page's current call site).
    let urls: [URL]
    var title: String? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var selection = 0

    init(url: URL, title: String? = nil, additionalURLs: [URL] = []) {
        var all = [url]
        for extra in additionalURLs where extra != url {
            all.append(extra)
        }
        self.urls = all
        self.title = title
    }

    private var currentURL: URL {
        urls.indices.contains(selection) ? urls[selection] : urls[0]
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()

            // One page → the single zoomable image, exactly as
            // before; several → a swipeable pager of the same
            // zoomable pages (page dots only then).
            TabView(selection: $selection) {
                ForEach(Array(urls.enumerated()), id: \.offset) { index, pageURL in
                    ZoomableImageView(url: pageURL) {
                        dismiss()
                    }
                    .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: urls.count > 1 ? .automatic : .never))
            .ignoresSafeArea()

            // Build 95 (W5): the close affordance takes the glass
            // language of the player panels (PlayerGlassPanel's
            // header close: a bold xmark in a filled circle) sized
            // for an artwork overlay, and sits at the token screen
            // margin inside the safe area — the old stock
            // xmark.circle.fill at size 32 with a magic 40 pt top
            // offset is gone. Dismissal is unchanged (this button
            // and the image tap both dismiss, as before).
            HStack(spacing: 10) {
                // Build 96 (Detail #17): share the visible image —
                // its real artwork URL, the only shareable form
                // the image has (no file is fabricated).
                ShareLink(item: currentURL) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Color.black.opacity(0.45)))
                        .overlay(
                            Circle().stroke(Color.white.opacity(0.25), lineWidth: 0.5)
                        )
                        .contentShape(Circle())
                }
                .accessibilityLabel(L("detail.share"))

                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Color.black.opacity(0.45)))
                        .overlay(
                            Circle().stroke(Color.white.opacity(0.25), lineWidth: 0.5)
                        )
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("common.close"))
            }
            .padding(AppTheme.spacingScreenMargin)
        }
        .safeAreaInset(edge: .bottom) {
            // Build 96 (Detail #17): the title caption — the
            // viewer is no longer an anonymous black screen.
            if let title, !title.isEmpty {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, AppTheme.spacingScreenMargin)
                    .padding(.vertical, 10)
                    .background(Color.black.opacity(0.55))
            }
        }
    }
}
