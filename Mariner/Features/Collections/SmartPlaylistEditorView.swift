import MarinerKit
import SwiftUI

/// Create or edit a smart playlist: name, primary sort and the shared browse
/// filter chips. The draft carries forward additional server rules.
struct SmartPlaylistEditorView: View {
    @MarinerStrings private var strings
    let playlist: SmartPlaylist?
    let client: MarinerClient
    let onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(SessionStore.self) private var session
    @State private var name: String
    @State private var draft: SmartPlaylistDraft
    @State private var showFilters = false
    @State private var store = SmartPlaylistsStore()

    init(playlist: SmartPlaylist?, client: MarinerClient, onSaved: @escaping () -> Void) {
        self.playlist = playlist
        self.client = client
        self.onSaved = onSaved
        _name = State(initialValue: playlist?.name ?? "")
        _draft = State(initialValue: SmartPlaylistDraft(playlist))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    MarinerField(label: strings.smartPlaylists.namePlaceholder) {
                        TextField(strings.smartPlaylists.namePlaceholder, text: $name)
                            .autocorrectionDisabled()
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text(strings.browse.sort)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(MarinerPalette.textMuted)
                        Menu {
                            Button(strings.smartPlaylists.defaultSort) { draft.primarySort = nil }
                            ForEach(BrowseSort.allCases) { option in
                                Button(option.displayLabel(in: strings)) { draft.primarySort = option.rawValue }
                            }
                        } label: {
                            HStack {
                                Text(sortSummary)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(MarinerPalette.textFoam)
                                Spacer()
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.caption)
                                    .foregroundStyle(MarinerPalette.textMuted)
                            }
                            .frame(minHeight: 44)
                            .padding(.horizontal, MarinerSpacing.md)
                            .background(
                                RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                                    .fill(MarinerPalette.surfaceContainer)
                            )
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text(strings.browse.filters)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(MarinerPalette.textMuted)
                        Text(filterSummary)
                            .font(.subheadline)
                            .foregroundStyle(MarinerPalette.textFoam)
                            .fixedSize(horizontal: false, vertical: true)
                        Button(strings.browse.filters) {
                            showFilters = true
                        }
                        .buttonStyle(SecondaryButtonStyle())
                    }

                    if let errorMessage = store.mutationError {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(MarinerPalette.error)
                    }

                    Button {
                        save()
                    } label: {
                        HStack(spacing: 8) {
                            if store.isMutating {
                                ProgressView().tint(MarinerPalette.onPrimary)
                            }
                            Text(strings.smartPlaylists.save)
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(
                        store.isMutating
                            || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                }
                .padding(MarinerSpacing.xl)
            }
            .scrollIndicators(.hidden)
            .marinerScreenBackground()
            .navigationTitle(playlist == nil ? strings.smartPlaylists.new : strings.smartPlaylists.edit)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(strings.smartPlaylists.cancel) { dismiss() }
                }
            }
        }
        .sheet(isPresented: $showFilters) {
            BrowseFilterSheet(filter: draft.filter) { updated in
                draft.filter = updated
            }
        }
        .onChange(of: store.authExpired) { _, expired in
            if expired {
                session.handleUnauthorized(for: client)
                dismiss()
            }
        }
    }

    private var sortSummary: String {
        let labels = draft.sorts.map { BrowseSort(rawValue: $0)?.displayLabel(in: strings) ?? $0 }
        return labels.isEmpty ? strings.smartPlaylists.defaultSort : labels.joined(separator: " · ")
    }

    private var filterSummary: String {
        let filter = draft.filter
        var parts: [String] = []
        if draft.retainedRuleCount > 0 {
            parts.append("\(strings.browse.filters): \(draft.retainedRuleCount)")
        }
        if let kind = filter.kind {
            switch kind {
            case "movie": parts.append(strings.libraryTypes.movie)
            case "tv": parts.append(strings.libraryTypes.tv)
            case "music": parts.append(strings.libraryTypes.music)
            default: parts.append(kind.capitalized)
            }
        }
        if let watched = filter.watched {
            parts.append(watched ? strings.browse.watched : strings.browse.unwatched)
        }
        if let days = filter.addedWithinDays {
            parts.append(String(format: strings.browse.daysFormat, days))
        }
        if let rating = filter.minimumRating {
            parts.append(String(format: strings.browse.ratingFormat, rating))
        }
        if let year = filter.minimumYear {
            parts.append(String(format: strings.browse.decadeFormat, year))
        }
        return parts.isEmpty ? strings.browse.all : parts.joined(separator: " · ")
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !store.isMutating else { return }

        let definition = draft
        Task {
            if await store.save(
                editing: playlist,
                name: trimmed,
                rules: definition.rules,
                sorts: definition.sorts,
                client: client
            ) != nil {
                onSaved()
                dismiss()
            }
        }
    }
}
