import Foundation
import MarinerKit
import SwiftUI

/// Native macOS subtitle manager over the shared `SubtitleManagerStore`:
/// discoverable tracks, on-demand provider search with language filters,
/// readable candidate preview, explicit download with quota feedback and
/// confirmed deletion of downloaded tracks. Every action stays fenced by the
/// current session and routes expiry through the shared session handler.
struct MacSubtitleManagementSheet: View {
    @MarinerStrings private var strings
    let itemId: String
    let itemTitle: String
    let itemFps: Double?
    let session: SessionStore.Session
    @Environment(SessionStore.self) private var sessionStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.marinerLayout) private var layout
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var store = SubtitleManagerStore()
    @State private var languageFilter: String?
    @State private var pendingRemoval: SubtitleTrack?

    private static let creditURL = URL(string: "https://opensubtitles.com")

    private struct LoadID: Equatable {
        let namespace: UUID
        let itemId: String
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
                .overlay(MarinerPalette.outlineVariant.opacity(0.35))
            ScrollView {
                VStack(alignment: .leading, spacing: layout.density.rowSpacing + 4) {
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
                .padding(.vertical, layout.density.rowSpacing)
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
        }
        .frame(minWidth: 520, idealWidth: 680, minHeight: 460, idealHeight: 620)
        .background(MarinerPalette.background)
        .task(id: LoadID(namespace: session.client.cacheNamespace, itemId: itemId)) {
            guard sessionStore.isCurrent(session.client) else { return }
            await store.loadTracks(itemId: itemId, client: session.client, force: true)
        }
        .onChange(of: store.authExpired) { _, expired in
            guard expired else { return }
            if sessionStore.isCurrent(session.client) {
                sessionStore.handleUnauthorized(for: session.client)
            }
            dismiss()
        }
        .onChange(of: sessionStore.currentSession?.id) { _, _ in
            if !sessionStore.isCurrent(session.client) {
                dismiss()
            }
        }
        .alert(
            removalTitle,
            isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { presented in
                    if !presented { pendingRemoval = nil }
                }
            )
        ) {
            Button(strings.subtitles.remove, role: .destructive) {
                guard let track = pendingRemoval else { return }
                pendingRemoval = nil
                delete(track)
            }
            Button(strings.collections.cancel, role: .cancel) {
                pendingRemoval = nil
            }
        } message: {
            Text(strings.subtitles.removeConfirm)
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: MarinerSpacing.md) {
            VStack(alignment: .leading, spacing: 2) {
                Text(strings.subtitles.heading)
                    .font(MarinerTypography.sectionTitle)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle = MacSubtitleManagementText.headerLine(
                    itemTitle: itemTitle,
                    itemFps: itemFps,
                    strings: strings,
                    locale: locale
                ) {
                    Text(subtitle)
                        .font(MarinerTypography.footnote)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 0)
            MacBrowseIconButton(
                icon: "xmark",
                label: strings.common.close,
                tint: MarinerPalette.textFoam
            ) {
                dismiss()
            }
        }
        .padding(.horizontal, layout.density.screenMargin)
        .padding(.top, layout.density.rowSpacing)
        .padding(.bottom, MarinerSpacing.xs)
    }

    private var tracksSection: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            tracksHeader
            creditLine
            if store.isLoadingTracks && !store.hasLoadedTracks {
                loadingRow(strings.common.loading)
            } else if store.tracksLoadFailed && store.tracks.isEmpty {
                MacLibraryInlineErrorView(
                    message: strings.subtitles.tracksFailed,
                    retry: retryTracks
                )
            } else if store.tracks.isEmpty {
                if store.hasLoadedTracks {
                    message(strings.subtitles.none)
                }
            } else {
                if store.tracksLoadFailed {
                    MacLibraryInlineErrorView(
                        message: strings.subtitles.tracksFailed,
                        retry: retryTracks
                    )
                }
                VStack(spacing: MarinerSpacing.sm) {
                    ForEach(store.tracks) { track in
                        MacSubtitleTrackRow(
                            track: track,
                            isDeleting: store.deletingTrackIds.contains(track.id),
                            onDelete: { pendingRemoval = track }
                        )
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var tracksHeader: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                availableHeading
                searchButton
            }
        } else {
            HStack(alignment: .center, spacing: MarinerSpacing.sm) {
                availableHeading
                Spacer(minLength: MarinerSpacing.sm)
                searchButton
            }
        }
    }

    private var availableHeading: some View {
        Text(strings.subtitles.available)
            .font(MarinerTypography.subheadlineSemibold)
            .foregroundStyle(MarinerPalette.textMuted)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    private var searchButton: some View {
        let title = store.isSearching
            ? strings.subtitles.searching
            : strings.subtitles.findOnline
        return MacHomeFocusableButton(
            accessibilityLabel: title,
            action: search
        ) {
            MacHomeButtonLabel(
                title: title,
                symbol: "magnifyingglass",
                primary: false,
                busy: store.isSearching
            )
        }
        .disabled(store.isSearching)
        .help(title)
    }

    private var creditLine: some View {
        MacBrowseFlowLayout(spacing: MarinerSpacing.xs) {
            Text(strings.subtitles.creditPrefix)
                .font(MarinerTypography.caption)
                .foregroundStyle(MarinerPalette.textMuted)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(
                    minHeight: max(44, layout.targets.minimumTargetHeight),
                    alignment: .leading
                )
            if let url = Self.creditURL {
                Link(strings.subtitles.creditLinkLabel, destination: url)
                    .font(MarinerTypography.caption.weight(.semibold))
                    .foregroundStyle(MarinerPalette.accent)
                    .frame(minHeight: max(44, layout.targets.minimumTargetHeight))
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
            MacLibraryInlineErrorView(
                message: strings.subtitles.searchFailed,
                retry: search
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
                        MacSubtitleCandidateRow(
                            candidate: candidate,
                            itemFps: itemFps,
                            isDownloading: store.downloadingCandidateIds.contains(candidate.id),
                            onPreview: { preview(candidate) },
                            onDownload: { download(candidate) }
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
        MacBrowseFlowLayout(spacing: MarinerSpacing.sm) {
            MacSubtitleLanguageChip(
                title: strings.subtitles.allLanguages,
                flag: nil,
                selected: activeFilter == nil
            ) {
                languageFilter = nil
            }
            ForEach(codes, id: \.self) { code in
                MacSubtitleLanguageChip(
                    title: SubtitleLanguage.displayName(for: code, locale: locale)
                        ?? code.uppercased(),
                    flag: SubtitleLanguage.flag(for: code),
                    selected: activeFilter == code
                ) {
                    languageFilter = code
                }
            }
        }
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
                            MacSubtitleManagementText.candidateName(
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
                    MacBrowseIconButton(
                        icon: "xmark",
                        label: "\(strings.common.close), \(strings.subtitles.preview)",
                        action: { store.clearPreview() }
                    )
                }
                if store.isPreviewing {
                    loadingRow(strings.subtitles.previewing)
                } else if store.previewFailure != nil {
                    VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                        errorText(strings.subtitles.previewFailed)
                        MacHomeFocusableButton(
                            accessibilityLabel: "\(strings.common.tryAgain), \(strings.subtitles.previewFailed)",
                            action: { preview(candidate) }
                        ) {
                            MacHomeButtonLabel(
                                title: strings.common.tryAgain,
                                primary: false
                            )
                        }
                        .help(strings.common.tryAgain)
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

    private var removalTitle: String {
        guard let pendingRemoval else { return strings.subtitles.remove }
        let name = MacSubtitleManagementText.trackName(
            pendingRemoval,
            strings: strings,
            locale: locale
        )
        return strings.removeTrack(name)
    }

    private func search() {
        guard sessionStore.isCurrent(session.client) else { return }
        languageFilter = nil
        Task {
            guard sessionStore.isCurrent(session.client) else { return }
            await store.search(client: session.client)
        }
    }

    private func preview(_ candidate: SubtitleCandidate) {
        guard sessionStore.isCurrent(session.client) else { return }
        Task {
            guard sessionStore.isCurrent(session.client) else { return }
            await store.preview(candidate, client: session.client)
        }
    }

    private func download(_ candidate: SubtitleCandidate) {
        guard sessionStore.isCurrent(session.client) else { return }
        Task {
            guard sessionStore.isCurrent(session.client) else { return }
            await store.download(candidate, client: session.client)
        }
    }

    private func delete(_ track: SubtitleTrack) {
        guard sessionStore.isCurrent(session.client) else { return }
        Task {
            guard sessionStore.isCurrent(session.client) else { return }
            await store.delete(trackId: track.id, client: session.client)
        }
    }

    private func retryTracks() {
        guard sessionStore.isCurrent(session.client) else { return }
        Task {
            guard sessionStore.isCurrent(session.client) else { return }
            await store.loadTracks(itemId: itemId, client: session.client, force: true)
        }
    }

    private func loadingRow(_ label: String) -> some View {
        HStack(spacing: MarinerSpacing.sm) {
            ProgressView()
                .tint(MarinerPalette.accent)
                .accessibilityHidden(true)
            Text(label)
                .font(MarinerTypography.footnote)
                .foregroundStyle(MarinerPalette.textMuted)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(minHeight: max(44, layout.targets.minimumTargetHeight), alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(label)
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(MarinerTypography.footnote)
            .foregroundStyle(MarinerPalette.textMuted)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func errorText(_ text: String) -> some View {
        Text(text)
            .font(MarinerTypography.footnote)
            .foregroundStyle(MarinerPalette.error)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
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
