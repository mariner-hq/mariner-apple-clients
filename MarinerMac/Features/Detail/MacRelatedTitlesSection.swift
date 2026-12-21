import Foundation
import MarinerKit
import SwiftUI

/// Pure presentation rules for the related-titles rail, shared by item, show
/// and season detail and by policy tests.
enum MacRelatedTitlesPresentation {
    static func target(for title: RelatedTitle) -> MacMediaTarget {
        switch title.kind {
        case .movie: .item(title.id)
        case .show: .show(title.id)
        }
    }

    static func cardData(
        for title: RelatedTitle,
        strings: AppStrings,
        locale: Locale
    ) -> MacLibraryPosterData {
        let yearText = title.year?.formatted(.number.grouping(.never).locale(locale))
        let subtitle: String?
        switch title.kind {
        case .movie:
            subtitle = yearText
        case .show:
            subtitle = MacMediaFormatting.metadataLine(
                [strings.common.tv, yearText].compactMap { $0 },
                locale: locale
            ).trimmedNonEmpty
        }
        return MacLibraryPosterData(
            id: title.id,
            title: title.title,
            subtitle: subtitle,
            artPath: title.posterUrl,
            aspect: 2.0 / 3.0,
            progress: nil
        )
    }

    /// Rail cards keep the theme's rail width and gain room at accessibility
    /// text sizes so wrapping titles stay readable without squeezing artwork.
    static func cardWidth(
        layout: MarinerThemeLayout,
        typeSize: DynamicTypeSize
    ) -> CGFloat {
        layout.cards.railCardWidth + (typeSize.isAccessibilitySize ? 56 : 0)
    }
}

/// Related titles rail for macOS item, show and season detail. Owns a
/// `RelatedTitlesStore`, keeps the loading task mounted while the optional
/// row starts empty, hides empty success rows, keeps failures retryable inline
/// and routes session expiry through the shared session handler only when the
/// client still belongs to the current session.
struct MacRelatedTitlesSection: View {
    @MarinerStrings private var strings
    let source: RelatedTitlesSource
    let client: MarinerClient
    @Environment(SessionStore.self) private var sessionStore
    @Environment(\.marinerLayout) private var layout
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var store = RelatedTitlesStore()

    private struct LoadID: Equatable {
        let namespace: UUID
        let source: RelatedTitlesSource
    }

    var body: some View {
        VStack(spacing: 0) { content }
            .task(id: LoadID(namespace: client.cacheNamespace, source: source)) {
                guard sessionStore.isCurrent(client) else { return }
                await store.load(source, client: client)
            }
            .onChange(of: store.authExpired) { _, expired in
                if expired,
                   store.matches(source, client: client),
                   sessionStore.isCurrent(client) {
                    sessionStore.handleUnauthorized(for: client)
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        if store.matches(source, client: client) {
            if store.items.isEmpty {
                if let error = store.errorMessage {
                    errorSection(error)
                }
            } else {
                VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
                    if let error = store.errorMessage {
                        MacLibraryInlineErrorView(message: error, retry: retry)
                    }
                    MacLibraryDetailSection(title: strings.detail.related) {
                        rail(store.items)
                    }
                }
            }
        }
    }

    private func rail(_ items: [RelatedTitle]) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: layout.density.rowSpacing + 4) {
                ForEach(items) { title in
                    link(title)
                }
            }
            .scrollTargetLayout()
            .padding(.vertical, 4)
        }
        .scrollTargetBehavior(.viewAligned)
        .scrollIndicators(.hidden)
        .focusSection()
    }

    private func link(_ title: RelatedTitle) -> some View {
        let data = MacRelatedTitlesPresentation.cardData(
            for: title,
            strings: strings,
            locale: locale
        )
        let target = MacRelatedTitlesPresentation.target(for: title)
        let width = MacRelatedTitlesPresentation.cardWidth(
            layout: layout,
            typeSize: typeSize
        )
        return MacLibraryFocusableNavigationLink(
            value: target,
            accessibilityLabel: data.accessibilityLabel
        ) {
            MacLibraryPosterCard(data: data, client: client)
                .frame(width: width, alignment: .leading)
        }
        .help(strings.openDetails(title.title))
    }

    private func errorSection(_ error: String) -> some View {
        VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
            Text(strings.detail.related)
                .font(MarinerTypography.itemTitle)
                .foregroundStyle(MarinerPalette.textFoam)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            MacLibraryInlineErrorView(message: error, retry: retry)
        }
    }

    private func retry() {
        guard sessionStore.isCurrent(client) else { return }
        Task {
            guard sessionStore.isCurrent(client) else { return }
            await store.load(source, client: client, force: true)
        }
    }
}
