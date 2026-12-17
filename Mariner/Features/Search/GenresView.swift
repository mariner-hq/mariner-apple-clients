import MarinerKit
import SwiftUI

struct GenresView: View {
    let client: MarinerClient
    @Environment(SessionStore.self) private var session
    @State private var genres: [Genre] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        ScrollView {
            content
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .marinerScreenBackground()
        .marinerDetailChrome(title: strings.genres.title)
        .task { await load() }
    }

    @ViewBuilder
    private var content: some View {
        if isLoading {
            LoadingStateView(label: strings.common.loading)
        } else if let errorMessage {
            MarinerMessageView(
                title: strings.genres.couldNotLoad,
                message: errorMessage,
                actionTitle: strings.common.tryAgain,
                action: { Task { await load() } }
            )
        } else if genres.isEmpty {
            MarinerMessageView(
                title: strings.genres.emptyTitle,
                message: strings.genres.emptyMessage
            )
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                ForEach(genres) { genre in
                    NavigationLink(value: AppRoute.genre(id: genre.id, name: genre.name)) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(genre.name)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(MarinerPalette.textFoam)
                                .lineLimit(2)
                            Text(strings.itemCount(genre.itemCount))
                                .font(.caption)
                                .foregroundStyle(MarinerPalette.textMuted)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(MarinerPalette.surfaceContainer)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
                        )
                        .accessibilityElement(children: .combine)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            genres = try await client.genres()
        } catch MarinerError.unauthorized {
            session.handleUnauthorized()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
