import MarinerKit
import SwiftUI

/// Create or edit a smart playlist: name, primary sort and the shared browse
/// filter chips. Existing unsupported rules are preserved unless the filter
/// controls are changed.
struct SmartPlaylistEditorView: View {
    let playlist: SmartPlaylist?
    let client: MarinerClient
    let onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(SessionStore.self) private var session
    @State private var name: String
    @State private var selectedSort: BrowseSort?
    @State private var filter: BrowseFilter
    @State private var initialFilter: BrowseFilter
    @State private var showFilters = false
    @State private var store = SmartPlaylistsStore()

    init(playlist: SmartPlaylist?, client: MarinerClient, onSaved: @escaping () -> Void) {
        self.playlist = playlist
        self.client = client
        self.onSaved = onSaved
        let initial = BrowseFilter(json: playlist?.rules)
        _name = State(initialValue: playlist?.name ?? "")
        _selectedSort = State(initialValue: playlist?.sorts?.first.flatMap { BrowseSort(rawValue: $0) })
        _filter = State(initialValue: initial)
        _initialFilter = State(initialValue: initial)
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
                            Button(strings.smartPlaylists.defaultSort) { selectedSort = nil }
                            ForEach(BrowseSort.allCases) { option in
                                Button(option.displayLabel) { selectedSort = option }
                            }
                        } label: {
                            HStack {
                                Text(selectedSort?.displayLabel ?? strings.smartPlaylists.defaultSort)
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
            BrowseFilterSheet(filter: filter) { updated in
                filter = updated
            }
        }
        .onChange(of: store.authExpired) { _, expired in
            if expired {
                session.handleUnauthorized()
                dismiss()
            }
        }
    }

    private var filterSummary: String {
        var parts: [String] = []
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

        let rules: JSONValue?
        if let playlist, filter == initialFilter {
            rules = playlist.rules
        } else {
            rules = filter.node?.jsonValue ?? .null
        }
        let sorts: [String]? = selectedSort.map { [$0.rawValue] } ?? []

        Task {
            if await store.save(
                editing: playlist,
                name: trimmed,
                rules: rules,
                sorts: sorts,
                client: client
            ) != nil {
                onSaved()
                dismiss()
            }
        }
    }
}
