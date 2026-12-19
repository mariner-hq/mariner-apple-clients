import MarinerKit
import SwiftUI

/// Detail subtitle manager: available tracks, on-demand provider search,
/// readable candidate preview without saving, explicit download into the
/// item's subtitle library, and confirmed deletion of downloaded tracks.
struct SubtitleManagementSheet: View {
    @MarinerStrings private var strings
    let itemId: String
    let itemTitle: String
    let itemFps: Double?
    let client: MarinerClient
    @Environment(\.dismiss) private var dismiss
    @Environment(SessionStore.self) private var session
    @Environment(\.marinerLayout) private var layout
    @Environment(\.locale) private var locale
    @State private var store = SubtitleManagerStore()
    @State private var languageFilter: String?
    @State private var pendingRemoval: SubtitleTrack?

    private static let creditURL = URL(string: "https://opensubtitles.com")

    private struct LoadID: Equatable {
        let namespace: UUID
        let itemId: String
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: layout.density.rowSpacing + 4) {
                    header
                    tracksSection
                    if store.deleteFailure != nil {
                        errorText(strings.subtitles.removeFailed)
                    }
                    searchSection
                    if let failure = store.downloadFailure {
                        errorText(downloadFailureText(failure))
                    }
                    previewSection
                }
                .padding(.horizontal, layout.density.screenMargin)
                .padding(.vertical, MarinerSpacing.lg)
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
            .marinerScreenBackground()
            .navigationTitle(strings.subtitles.heading)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(strings.common.close) { dismiss() }
                }
            }
        }
        .task(id: LoadID(namespace: client.cacheNamespace, itemId: itemId)) {
            await store.loadTracks(itemId: itemId, client: client, force: true)
        }
        .onChange(of: store.authExpired) { _, expired in
            if expired {
                session.handleUnauthorized(for: client)
                dismiss()
            }
        }
        .alert(
            removalTitle,
            isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }
            )
        ) {
            Button(strings.subtitles.remove, role: .destructive) {
                guard let track = pendingRemoval else { return }
                pendingRemoval = nil
                Task { await store.delete(trackId: track.id, client: client) }
            }
            Button(strings.collections.cancel, role: .cancel) {
                pendingRemoval = nil
            }
        } message: {
            Text(strings.subtitles.removeConfirm)
        }
    }

    private var removalTitle: String {
        guard let pendingRemoval else { return strings.subtitles.remove }
        let name = SubtitleManagementText.trackName(
            pendingRemoval,
            strings: strings,
            locale: locale
        )
        return strings.removeTrack(name)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.xs) {
            if let itemFps {
                let fpsText = "\(SubtitleManagementText.formatFps(itemFps, locale: locale)) \(strings.subtitles.fps)"
                Text(MediaFormatting.metadataLine([itemTitle, fpsText], locale: locale))
                    .font(MarinerTypography.heading)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            } else {
                Text(itemTitle)
                    .font(MarinerTypography.heading)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
        }
    }

    private var tracksSection: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            HStack(alignment: .center, spacing: MarinerSpacing.sm) {
                Text(strings.subtitles.available)
                    .font(MarinerTypography.subheadlineSemibold)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: MarinerSpacing.sm)
                searchButton
            }
            creditLine
            if store.isLoadingTracks && !store.hasLoadedTracks {
                loadingRow(strings.common.loading)
            } else if store.tracksLoadFailed && store.tracks.isEmpty {
                MarinerInlineErrorView(
                    message: strings.subtitles.tracksFailed,
                    retry: retryTracks
                )
            } else if store.tracks.isEmpty {
                if store.hasLoadedTracks {
                    message(strings.subtitles.none)
                }
            } else {
                if store.tracksLoadFailed {
                    MarinerInlineErrorView(
                        message: strings.subtitles.tracksFailed,
                        retry: retryTracks
                    )
                }
                VStack(spacing: MarinerSpacing.sm) {
                    ForEach(store.tracks) { track in
                        SubtitleTrackRow(
                            track: track,
                            isDeleting: store.deletingTrackIds.contains(track.id),
                            onDelete: { pendingRemoval = track }
                        )
                    }
                }
            }
        }
    }

    private var searchButton: some View {
        Button {
            languageFilter = nil
            Task { await store.search(client: client) }
        } label: {
            HStack(spacing: MarinerSpacing.xs + 2) {
                if store.isSearching {
                    ProgressView()
                        .controlSize(.small)
                        .tint(MarinerPalette.textFoam)
                }
                Text(store.isSearching ? strings.subtitles.searching : strings.subtitles.findOnline)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .buttonStyle(SecondaryButtonStyle())
        .disabled(store.isSearching)
        .accessibilityLabel(store.isSearching ? strings.subtitles.searching : strings.subtitles.findOnline)
    }

    private var creditLine: some View {
        FlowLayout(spacing: MarinerSpacing.xs) {
            Text(strings.subtitles.creditPrefix)
                .font(MarinerTypography.caption)
                .foregroundStyle(MarinerPalette.textMuted)
            if let url = Self.creditURL {
                Link(strings.subtitles.creditLinkLabel, destination: url)
                    .font(MarinerTypography.caption.weight(.semibold))
                    .foregroundStyle(MarinerPalette.accent)
                    .frame(minHeight: 44)
                    .accessibilityLabel(strings.subtitles.creditLinkLabel)
            }
        }
    }

    @ViewBuilder
    private var searchSection: some View {
        if store.isSearching {
            loadingRow(strings.subtitles.searching)
        } else if let failure = store.searchFailure {
            searchFailureView(failure)
        }
        if !store.candidates.isEmpty {
            candidateSection
        }
    }

    @ViewBuilder
    private func searchFailureView(_ failure: SubtitleSearchFailure) -> some View {
        switch failure {
        case .noResults:
            message(strings.subtitles.noneFound)
        case .disabled:
            errorText(strings.subtitles.disabled)
        case .failed:
            MarinerInlineErrorView(
                message: strings.subtitles.searchFailed,
                retry: { Task { await store.search(client: client) } }
            )
        }
    }

    private var candidateSection: some View {
        let sorted = SubtitleCandidateOrdering.sorted(store.candidates, itemFps: itemFps)
        let languageCodes = SubtitleCandidateOrdering.languageCodes(in: store.candidates)
        let activeFilter = activeLanguageFilter(from: languageCodes)
        let visible = sorted.filter { candidate in
            guard let activeFilter else { return true }
            return SubtitleCandidateOrdering.normalizedLanguage(candidate.language) == activeFilter
        }
        return VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            if languageCodes.count > 1 {
                languageChips(codes: languageCodes, activeFilter: activeFilter)
            }
            if visible.isEmpty {
                message(strings.subtitles.noLanguageResults)
            } else {
                VStack(spacing: MarinerSpacing.sm) {
                    ForEach(visible) { candidate in
                        SubtitleCandidateRow(
                            candidate: candidate,
                            itemFps: itemFps,
                            isDownloading: store.downloadingCandidateIds.contains(candidate.id),
                            onPreview: {
                                Task { await store.preview(candidate, client: client) }
                            },
                            onDownload: {
                                Task { await store.download(candidate, client: client) }
                            }
                        )
                    }
                }
            }
        }
    }

    private func activeLanguageFilter(from codes: [String]) -> String? {
        languageFilter.flatMap { codes.contains($0) ? $0 : nil }
    }

    private func languageChips(codes: [String], activeFilter: String?) -> some View {
        FlowLayout(spacing: MarinerSpacing.sm) {
            languageChip(
                code: nil,
                title: strings.subtitles.allLanguages,
                flag: nil,
                selected: activeFilter == nil
            )
            ForEach(codes, id: \.self) { code in
                languageChip(
                    code: code,
                    title: SubtitleLanguage.displayName(for: code, locale: locale)
                        ?? code.uppercased(),
                    flag: SubtitleLanguage.flag(for: code),
                    selected: activeFilter == code
                )
            }
        }
    }

    private func languageChip(
        code: String?,
        title: String,
        flag: String?,
        selected: Bool
    ) -> some View {
        Button {
            languageFilter = code
        } label: {
            HStack(spacing: MarinerSpacing.xs) {
                if let flag {
                    Text(flag)
                        .accessibilityHidden(true)
                }
                Text(title)
                    .font(MarinerTypography.caption.weight(.semibold))
                    .foregroundStyle(
                        selected ? MarinerPalette.onPrimary : MarinerPalette.textMuted
                    )
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, MarinerSpacing.md)
            .frame(minHeight: 44)
            .background(
                Capsule().fill(
                    selected ? MarinerPalette.accent : MarinerPalette.surfaceContainerHigh
                )
            )
            .overlay(
                Capsule().stroke(
                    selected
                        ? MarinerPalette.accent
                        : MarinerPalette.outlineVariant.opacity(0.6),
                    lineWidth: 1
                )
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private var previewSection: some View {
        if let candidate = store.previewCandidate {
            VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                HStack(alignment: .top, spacing: MarinerSpacing.sm) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(strings.subtitles.preview)
                            .font(MarinerTypography.footnoteSemibold)
                            .foregroundStyle(MarinerPalette.textMuted)
                            .accessibilityAddTraits(.isHeader)
                        Text(
                            SubtitleManagementText.candidateName(
                                candidate,
                                strings: strings,
                                locale: locale
                            )
                        )
                        .font(MarinerTypography.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        store.clearPreview()
                    } label: {
                        Image(systemName: "xmark")
                            .font(MarinerTypography.iconBody)
                            .foregroundStyle(MarinerPalette.textMuted)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(strings.common.close)
                }
                if store.isPreviewing {
                    loadingRow(strings.subtitles.previewing)
                } else if store.previewFailure != nil {
                    VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                        errorText(strings.subtitles.previewFailed)
                        Button(strings.common.tryAgain) {
                            Task { await store.preview(candidate, client: client) }
                        }
                        .buttonStyle(SecondaryButtonStyle())
                        .accessibilityLabel("\(strings.common.tryAgain), \(strings.subtitles.previewFailed)")
                    }
                } else if let text = store.previewText {
                    Text(text)
                        .font(MarinerTypography.footnote)
                        .foregroundStyle(MarinerPalette.onSurfaceVariant)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            .padding(layout.density.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .fill(MarinerPalette.surfaceContainer)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .stroke(MarinerPalette.outlineVariant.opacity(0.5), lineWidth: 1)
            )
        }
    }

    private func retryTracks() {
        Task { await store.loadTracks(itemId: itemId, client: client, force: true) }
    }

    private func loadingRow(_ label: String) -> some View {
        HStack(spacing: MarinerSpacing.sm) {
            ProgressView()
                .tint(MarinerPalette.accent)
            Text(label)
                .font(MarinerTypography.footnote)
                .foregroundStyle(MarinerPalette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(minHeight: 44, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(label)
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(MarinerTypography.footnote)
            .foregroundStyle(MarinerPalette.textMuted)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func errorText(_ text: String) -> some View {
        Text(text)
            .font(MarinerTypography.footnote)
            .foregroundStyle(MarinerPalette.error)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func downloadFailureText(_ failure: SubtitleDownloadFailure) -> String {
        switch failure {
        case .quotaExceeded:
            return strings.subtitles.quotaExceeded
        case .disabled:
            return strings.subtitles.disabled
        case .failed:
            return strings.subtitles.downloadFailed
        }
    }
}
