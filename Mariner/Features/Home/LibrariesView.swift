import MarinerKit
import SwiftUI

/// Lists the libraries the signed-in viewer can access. Each row pushes the
/// shared browse grid scoped to that library.
struct LibrariesView: View {
    let store: HomeStore
    let client: MarinerClient

    var body: some View {
        NavigationStack {
            ScrollView {
                content
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 32)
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
        VStack(alignment: .leading, spacing: 20) {
            Text("Libraries")
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(MarinerPalette.textFoam)
                .padding(.top, 4)

            switch store.state {
            case .idle, .loading:
                ProgressView()
                    .tint(MarinerPalette.accent)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 48)
            case let .failed(message):
                MarinerMessageView(
                    title: "Could not load libraries",
                    message: message,
                    actionTitle: "Try again",
                    action: { Task { await store.refresh(client: client) } }
                )
            case let .loaded(feed):
                if feed.libraries.isEmpty {
                    MarinerMessageView(
                        title: "No libraries yet",
                        message: "Add a library in the Mariner web app to get started."
                    )
                } else {
                    LazyVStack(spacing: 10) {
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
    let library: MediaLibrary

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
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(MarinerPalette.accent)
                .frame(width: 42, height: 42)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(MarinerPalette.accent.opacity(0.12))
                )
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(library.name)
                    .font(.system(size: 16, weight: .semibold))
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
        .padding(14)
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

    private var subtitle: String {
        let items = library.itemCount == 1 ? "1 item" : "\(library.itemCount) items"
        return "\(library.kindLabel) · \(items)"
    }
}
