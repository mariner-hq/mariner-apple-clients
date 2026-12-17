import MarinerKit
import SwiftUI

/// Lists the libraries the signed-in viewer can access. Each row pushes the
/// shared browse grid scoped to that library.
struct LibrariesView: View {
    @MarinerStrings private var strings
    let store: HomeStore
    let client: MarinerClient
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        NavigationStack {
            ScrollView {
                content
                    .padding(.horizontal, layout.density.screenMargin)
                    .padding(.top, MarinerSpacing.sm)
                    .padding(.bottom, 32)
                    .marinerContentWidth()
            }
            .scrollIndicators(.hidden)
            .marinerScreenBackground()
            .toolbar(.hidden, for: .navigationBar)
            .marinerDestinations(client: client)
            .refreshable {
                await store.refresh(client: client)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        VStack(alignment: .leading, spacing: layout.density.detailSpacing) {
            Text(strings.libraries.title)
                .font(MarinerTypography.screenTitle)
                .foregroundStyle(MarinerPalette.textFoam)
                .padding(.top, MarinerSpacing.xs)

            switch store.state {
            case .idle, .loading:
                ProgressView()
                    .tint(MarinerPalette.accent)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 48)
            case let .failed(message):
                MarinerMessageView(
                    title: strings.libraries.couldNotLoad,
                    message: message,
                    actionTitle: strings.common.tryAgain,
                    action: { Task { await store.refresh(client: client) } }
                )
            case let .loaded(feed):
                if feed.libraries.isEmpty {
                    MarinerMessageView(
                        title: strings.libraries.noLibrariesTitle,
                        message: strings.libraries.noLibrariesMessage
                    )
                } else {
                    LazyVStack(spacing: layout.density.rowSpacing) {
                        ForEach(feed.libraries) { library in
                            NavigationLink(value: AppRoute(library: library)) {
                                LibraryRow(library: library)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }
}

private struct LibraryRow: View {
    @MarinerStrings private var strings
    let library: MediaLibrary
    @Environment(\.marinerLayout) private var layout

    private var iconName: String {
        switch library.type {
        case "movie": "film.fill"
        case "tv": "tv.fill"
        case "music": "music.note"
        default: "folder.fill"
        }
    }

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: iconName)
                .font(MarinerTypography.heading)
                .foregroundStyle(MarinerPalette.accent)
                .frame(width: 42, height: 42)
                .background(
                    RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                        .fill(MarinerPalette.accent.opacity(0.12))
                )
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(library.name)
                    .font(MarinerTypography.bodySemibold)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(MarinerPalette.textMuted)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(MarinerPalette.textMuted)
                .accessibilityHidden(true)
        }
        .padding(layout.density.cardPadding)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(
                    MarinerPalette.outlineVariant.opacity(layout.chrome.usesSolidChrome ? 0.65 : 0.35),
                    lineWidth: layout.focus.borderWidth
                )
        )
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String {
        "\(library.kindLabel) · \(strings.itemCount(library.itemCount))"
    }
}
