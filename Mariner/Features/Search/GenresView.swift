import MarinerKit
import SwiftUI

struct GenresView: View {
    @MarinerStrings private var strings
    let client: MarinerClient
    @Environment(SessionStore.self) private var session
    @State private var store = GenresStore()

    var body: some View {
        ScrollView {
            content
                .padding(.horizontal, MarinerSpacing.xl)
                .padding(.top, MarinerSpacing.sm)
                .padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .marinerScreenBackground()
        .marinerDetailChrome(title: strings.genres.title)
        .task { await store.load(client: client) }
        .onChange(of: store.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
    }

    @ViewBuilder
    private var content: some View {
        if store.isLoading && store.genres.isEmpty {
            LoadingStateView(label: strings.common.loading)
        } else if let errorMessage = store.errorMessage, store.genres.isEmpty {
            MarinerMessageView(
                title: strings.genres.couldNotLoad,
                message: errorMessage,
                actionTitle: strings.common.tryAgain,
                action: { Task { await store.load(client: client) } }
            )
        } else if store.genres.isEmpty {
            MarinerMessageView(
                title: strings.genres.emptyTitle,
                message: strings.genres.emptyMessage
            )
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                ForEach(store.genres) { genre in
                    NavigationLink(value: AppRoute.genre(id: genre.id, name: genre.name)) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(genre.name)
                                .font(MarinerTypography.bodySemibold)
                                .foregroundStyle(MarinerPalette.textFoam)
                                .lineLimit(2)
                            Text(strings.itemCount(genre.itemCount))
                                .font(.caption)
                                .foregroundStyle(MarinerPalette.textMuted)
                        }
                        .padding(MarinerSpacing.compact)
                        .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                                .fill(MarinerPalette.surfaceContainer)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                                .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
                        )
                        .accessibilityElement(children: .combine)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

}
