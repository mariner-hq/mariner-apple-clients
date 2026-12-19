import MarinerKit
import SwiftUI

/// Chip-based filter editor for browse scopes. Produces a `BrowseFilter` that
/// `BrowseStore` encodes into the server's recursive filter tree.
struct BrowseFilterSheet: View {
    @MarinerStrings private var strings
    let section: LibrarySection?
    let onApply: (BrowseFilter) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.marinerLayout) private var layout
    @State private var draft: BrowseFilter

    init(
        filter: BrowseFilter,
        section: LibrarySection? = nil,
        onApply: @escaping (BrowseFilter) -> Void
    ) {
        self.section = section
        self.onApply = onApply
        var initial = filter
        if section != nil { initial.kind = nil }
        _draft = State(initialValue: initial)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if section == nil {
                        section(title: strings.browse.kind) {
                            chip(strings.browse.all, selected: draft.kind == nil) { draft.kind = nil }
                            chip(strings.libraryTypes.movie, selected: draft.kind == "movie") { draft.kind = "movie" }
                            chip(strings.libraryTypes.tv, selected: draft.kind == "tv") { draft.kind = "tv" }
                            chip(strings.libraryTypes.music, selected: draft.kind == "music") { draft.kind = "music" }
                        }
                    }

                    section(title: strings.browse.watched) {
                        chip(strings.browse.all, selected: draft.watched == nil) { draft.watched = nil }
                        chip(strings.browse.watched, selected: draft.watched == true) { draft.watched = true }
                        chip(strings.browse.unwatched, selected: draft.watched == false) { draft.watched = false }
                    }

                    section(title: strings.browse.addedWithin) {
                        chip(strings.browse.all, selected: draft.addedWithinDays == nil) { draft.addedWithinDays = nil }
                        ForEach([7, 30, 90], id: \.self) { days in
                            chip(String(format: strings.browse.daysFormat, days), selected: draft.addedWithinDays == days) {
                                draft.addedWithinDays = days
                            }
                        }
                    }

                    section(title: strings.browse.minRating) {
                        chip(strings.browse.all, selected: draft.minimumRating == nil) { draft.minimumRating = nil }
                        ForEach([7, 8, 9], id: \.self) { rating in
                            chip(String(format: strings.browse.ratingFormat, rating), selected: draft.minimumRating == rating) {
                                draft.minimumRating = rating
                            }
                        }
                    }

                    section(title: strings.browse.decade) {
                        chip(strings.browse.all, selected: draft.minimumYear == nil) { draft.minimumYear = nil }
                        ForEach([2020, 2010, 2000, 1990], id: \.self) { year in
                            chip(String(format: strings.browse.decadeFormat, year), selected: draft.minimumYear == year) {
                                draft.minimumYear = year
                            }
                        }
                    }

                    Button(strings.browse.clearAll) {
                        draft = BrowseFilter()
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(draft.isEmpty)

                    Button(strings.browse.apply) {
                        var applied = draft
                        if section != nil { applied.kind = nil }
                        onApply(applied)
                        dismiss()
                    }
                    .buttonStyle(PrimaryButtonStyle())
                }
                .padding(layout.density.screenMargin)
            }
            .scrollIndicators(.hidden)
            .marinerScreenBackground()
            .navigationTitle(strings.browse.filters)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(strings.common.close) { dismiss() }
                }
            }
        }
    }

    private func section<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(MarinerTypography.heading)
                .foregroundStyle(MarinerPalette.textFoam)
            FlowLayout(spacing: 8) {
                content()
            }
        }
    }

    private func chip(_ label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(selected ? MarinerPalette.onPrimary : MarinerPalette.textFoam)
                .padding(.horizontal, MarinerSpacing.md)
                .frame(minHeight: 44)
                .background(
                    Capsule().fill(selected ? MarinerPalette.accent : MarinerPalette.surfaceContainer)
                )
                .overlay(
                    Capsule().stroke(
                        selected ? MarinerPalette.accent : MarinerPalette.outlineVariant.opacity(0.6),
                        lineWidth: layout.focus.borderWidth
                    )
                )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
