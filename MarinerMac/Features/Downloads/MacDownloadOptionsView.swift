import MarinerKit
import SwiftUI

/// macOS prepared-copy download sheet opened from item detail through the
/// shell's macDownload environment callback. It uses the shared
/// DownloadOptionsStore and the account-scoped DownloadsStore; original-file
/// export is intentionally not part of this surface.
struct MacDownloadOptionsView: View {
    @MarinerStrings private var strings
    let item: MediaItem
    let session: SessionStore.Session
    let downloads: DownloadsStore
    let onViewDownloads: (() -> Void)?
    @Environment(SessionStore.self) private var sessionStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.marinerLayout) private var layout
    @Environment(\.locale) private var locale
    @State private var optionsStore = DownloadOptionsStore()
    @State private var draft = MacDownloadOptionsDraft()
    @State private var createdDownload: DownloadItem?

    init(
        item: MediaItem,
        session: SessionStore.Session,
        downloads: DownloadsStore,
        onViewDownloads: (() -> Void)? = nil
    ) {
        self.item = item
        self.session = session
        self.downloads = downloads
        self.onViewDownloads = onViewDownloads
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
                .overlay(MarinerPalette.outlineVariant.opacity(0.35))
            ScrollView {
                VStack(alignment: .leading, spacing: layout.density.rowSpacing + 4) {
                    HStack(alignment: .center, spacing: MarinerSpacing.md) {
                        artworkThumbnail()
                        Text(item.displayTitle)
                            .font(MarinerTypography.bodySemibold)
                            .foregroundStyle(MarinerPalette.textFoam)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    content
                }
                .padding(layout.density.screenMargin)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.hidden)
        }
        .frame(minWidth: 520, idealWidth: 560, minHeight: 420, idealHeight: 520)
        .background(MarinerPalette.background)
        .task(id: item.id) {
            sessionStore.itemEnrichment?.seed(item, client: session.client)
            await load()
        }
        .onChange(of: optionsStore.authExpired) { _, expired in
            guard expired else { return }
            if MacDownloadsAuthorization.routeOptionsExpiry(
                authExpired: expired,
                sessionStore: sessionStore,
                client: session.client
            ) {
                dismiss()
            }
        }
        .onChange(of: downloads.authExpired) { _, expired in
            guard expired else { return }
            if MacDownloadsAuthorization.routeExpiredSession(
                downloads: downloads,
                sessionStore: sessionStore,
                client: session.client
            ) {
                dismiss()
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: MarinerSpacing.sm) {
            Text(strings.downloads.dialogTitle)
                .font(MarinerTypography.sectionTitle)
                .foregroundStyle(MarinerPalette.textFoam)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Button(createdDownload == nil ? strings.downloads.cancel : strings.common.close) {
                dismiss()
            }
            .buttonStyle(MacLibrarySecondaryButtonStyle())
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel(createdDownload == nil ? strings.downloads.cancel : strings.common.close)
        }
        .padding(.horizontal, layout.density.screenMargin)
        .padding(.top, layout.density.rowSpacing)
        .padding(.bottom, MarinerSpacing.sm)
    }

    @ViewBuilder
    private var content: some View {
        if let createdDownload {
            successView(createdDownload)
        } else if optionsStore.isLoading && optionsStore.options == nil {
            MacLibraryLoadingView(label: strings.common.loading)
        } else if let errorMessage = optionsStore.errorMessage, optionsStore.options == nil {
            MacLibraryMessageView(
                title: strings.downloads.optionsFailed,
                message: errorMessage,
                actionTitle: strings.common.tryAgain,
                action: { Task { await load() } }
            )
        } else if let options = optionsStore.options {
            loadedContent(options)
        } else {
            Text(strings.downloads.noOptions)
                .font(MarinerTypography.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
        }
    }

    @ViewBuilder
    private func loadedContent(_ options: DownloadOptions) -> some View {
        let choices = DownloadSubtitleChoice.choices(from: optionsStore.tracks)
        let recommended = MacDownloadOptionsDraft.recommendedMode(for: optionsStore.technicalInfo)
        Text(strings.downloads.copyNote)
            .font(MarinerTypography.footnote)
            .foregroundStyle(MarinerPalette.textMuted)
            .fixedSize(horizontal: false, vertical: true)

        if options.tiers.isEmpty {
            Text(strings.downloads.noOptions)
                .font(MarinerTypography.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            copySummary(recommended: recommended)
            labeledPicker(strings.downloads.quality) {
                Picker(strings.downloads.quality, selection: $draft.selectedTier) {
                    ForEach(options.tiers) { tier in
                        Text(strings.downloadTierOption(tier))
                            .tag(Optional(tier.name))
                    }
                }
                .pickerStyle(.menu)
                .tint(MarinerPalette.accent)
                .accessibilityLabel(strings.downloads.quality)
            }
        }

        subtitleSection(choices: choices)
        codecSection(options: options)
        hdrSection(options: options)

        if let error = downloads.errorMessage {
            VStack(alignment: .leading, spacing: 2) {
                Text(strings.downloads.failed)
                    .font(MarinerTypography.footnoteSemibold)
                    .foregroundStyle(MarinerPalette.error)
                Text(error)
                    .font(MarinerTypography.caption)
                    .foregroundStyle(MarinerPalette.error)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        }

        Button {
            startCopy(options: options, choices: choices)
        } label: {
            HStack(spacing: MarinerSpacing.sm) {
                if downloads.isStartingDownload {
                    ProgressView()
                        .tint(MarinerPalette.onPrimary)
                        .accessibilityHidden(true)
                } else if recommended == .copy {
                    Image(systemName: "arrow.down.circle.fill")
                        .accessibilityHidden(true)
                }
                Text(downloads.isStartingDownload ? strings.downloads.starting : strings.downloads.start)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .buttonStyle(MacDownloadsPrimaryButtonStyle())
        .disabled(downloads.isStartingDownload || options.tiers.isEmpty)
        .keyboardShortcut(.defaultAction)
        .accessibilityLabel(
            downloads.isStartingDownload ? strings.downloads.starting : strings.downloads.start
        )
    }

    private func copySummary(recommended: DownloadMode) -> some View {
        HStack(alignment: .center, spacing: MarinerSpacing.sm) {
            Image(systemName: "arrow.down.circle.fill")
                .font(MarinerTypography.iconBody)
                .foregroundStyle(MarinerPalette.accent)
                .accessibilityHidden(true)
            Text(strings.downloads.downloadCopy)
                .font(MarinerTypography.bodySemibold)
                .foregroundStyle(MarinerPalette.textFoam)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if recommended == .copy {
                MacLibraryTagChip(text: strings.downloads.recommended)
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
                .stroke(MarinerPalette.accent.opacity(0.45), lineWidth: layout.focus.borderWidth)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            recommended == .copy
                ? "\(strings.downloads.downloadCopy), \(strings.downloads.recommended)"
                : strings.downloads.downloadCopy
        )
    }

    @ViewBuilder
    private func subtitleSection(choices: [DownloadSubtitleChoice]) -> some View {
        if !choices.isEmpty {
            labeledPicker(strings.downloads.subtitleTrack) {
                Picker(strings.downloads.subtitleTrack, selection: $draft.selectedSubtitleTrackId) {
                    Text(strings.downloads.subtitlesNone)
                        .tag(Optional<String>.none)
                    ForEach(choices) { choice in
                        Text(choice.label(locale: locale, burnInLabel: strings.downloads.subtitleBurnIn))
                            .tag(Optional(choice.id))
                    }
                }
                .pickerStyle(.menu)
                .tint(MarinerPalette.accent)
                .accessibilityLabel(strings.downloads.subtitleTrack)
            }
        } else if optionsStore.isLoadingTracks && optionsStore.tracksErrorMessage == nil {
            HStack(spacing: MarinerSpacing.sm) {
                ProgressView()
                    .controlSize(.small)
                    .tint(MarinerPalette.accent)
                    .accessibilityHidden(true)
                Text(strings.common.loading)
                    .font(MarinerTypography.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
            }
            .frame(minHeight: 32)
        }
        if let tracksError = optionsStore.tracksErrorMessage {
            VStack(alignment: .leading, spacing: 2) {
                Text(strings.downloads.tracksFailed)
                    .font(MarinerTypography.footnoteSemibold)
                    .foregroundStyle(MarinerPalette.error)
                Text(tracksError)
                    .font(MarinerTypography.caption)
                    .foregroundStyle(MarinerPalette.error)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder
    private func codecSection(options: DownloadOptions) -> some View {
        let effectiveCodec = options.codecs.first { $0.videoCodec == draft.selectedCodec }
            ?? options.codecs.first
        if let effectiveCodec {
            if effectiveCodec.hardware {
                Text(strings.downloads.hardwareNote)
                    .font(MarinerTypography.caption)
                    .foregroundStyle(MarinerPalette.accent)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !effectiveCodec.isH264 {
                Label(strings.downloads.codecWarning, systemImage: "exclamationmark.triangle.fill")
                    .font(MarinerTypography.caption)
                    .foregroundStyle(MarinerPalette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        if options.codecs.count > 1 {
            Button {
                draft.isShowingMoreCodecOptions.toggle()
            } label: {
                Label(
                    strings.downloads.moreOptions,
                    systemImage: draft.isShowingMoreCodecOptions ? "chevron.up" : "chevron.down"
                )
                .font(MarinerTypography.footnoteSemibold)
                .foregroundStyle(MarinerPalette.accent)
                .frame(minHeight: max(44, layout.targets.minimumTargetHeight), alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(strings.downloads.moreOptions)
            if draft.isShowingMoreCodecOptions {
                labeledPicker(strings.downloads.codec) {
                    Picker(
                        strings.downloads.codec,
                        selection: Binding(
                            get: { draft.selectedCodec },
                            set: { newValue in
                                draft.selectCodec(
                                    newValue,
                                    options: options,
                                    technicalInfo: optionsStore.technicalInfo
                                )
                            }
                        )
                    ) {
                        ForEach(options.codecs) { codec in
                            Text(strings.downloadCodecLabel(codec))
                                .tag(Optional(codec.videoCodec))
                        }
                    }
                    .pickerStyle(.menu)
                    .tint(MarinerPalette.accent)
                    .accessibilityLabel(strings.downloads.codec)
                }
            }
        }
    }

    @ViewBuilder
    private func hdrSection(options: DownloadOptions) -> some View {
        let technical = optionsStore.technicalInfo
        if draft.isHDREligible(options: options, technicalInfo: technical) {
            let title = technical?.sourceHdr == true
                ? strings.player.hdr
                : strings.player.tenBit
            Toggle(isOn: $draft.isHDRRequested) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(MarinerTypography.bodySemibold)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(strings.downloads.hdrHint)
                        .font(MarinerTypography.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.checkbox)
            .tint(MarinerPalette.accent)
            .frame(minHeight: 44)
            .padding(layout.density.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .fill(MarinerPalette.surfaceContainer)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .stroke(
                        MarinerPalette.outlineVariant.opacity(0.35),
                        lineWidth: layout.focus.borderWidth
                    )
            )
            .disabled(downloads.isStartingDownload)
            .accessibilityLabel(title)
            .accessibilityHint(strings.downloads.hdrHint)
            .help(strings.downloads.hdrHint)
        }
    }

    private func artworkThumbnail(width: CGFloat = 52, height: CGFloat = 78) -> some View {
        MacArtwork(client: session.client, path: item.cardArtworkPath, rendition: .thumbnail)
            .frame(width: width, height: height)
            .clipShape(
                RoundedRectangle(cornerRadius: MarinerRadius.small, style: .continuous)
            )
            .accessibilityHidden(true)
    }

    private func successView(_ download: DownloadItem) -> some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.lg) {
            HStack(alignment: .top, spacing: MarinerSpacing.md) {
                artworkThumbnail()
                VStack(alignment: .leading, spacing: MarinerSpacing.xs) {
                    HStack(spacing: MarinerSpacing.md) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(MarinerTypography.iconTitle2)
                            .foregroundStyle(MarinerPalette.accent)
                            .accessibilityHidden(true)
                        Text(strings.downloads.complete)
                            .font(MarinerTypography.heading)
                            .foregroundStyle(MarinerPalette.textFoam)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                    }
                    Text(item.displayTitle)
                        .font(MarinerTypography.subheadline)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(strings.downloadStatus(download.status))
                        .font(MarinerTypography.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let onViewDownloads {
                Button(strings.downloads.viewDownloads) {
                    dismiss()
                    onViewDownloads()
                }
                .buttonStyle(MacDownloadsPrimaryButtonStyle())
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel(strings.downloads.viewDownloads)
            }
            Button(strings.common.close) {
                dismiss()
            }
            .buttonStyle(MacLibrarySecondaryButtonStyle())
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel(strings.common.close)
        }
        .padding(layout.density.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(MarinerPalette.accent.opacity(0.35), lineWidth: layout.focus.borderWidth)
        )
    }

    private func labeledPicker<Content: View>(
        _ label: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.xs) {
            Text(label)
                .font(MarinerTypography.captionSemibold)
                .foregroundStyle(MarinerPalette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(layout.density.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: layout.focus.borderWidth)
        )
    }

    private func load() async {
        guard sessionStore.isCurrent(session.client) else { return }
        await optionsStore.load(itemId: item.id, client: session.client)
        guard let loaded = optionsStore.options else { return }
        draft.normalize(
            options: loaded,
            tracks: optionsStore.tracks,
            technicalInfo: optionsStore.technicalInfo
        )
    }

    private func startCopy(options: DownloadOptions, choices: [DownloadSubtitleChoice]) {
        guard !downloads.isStartingDownload,
              !options.tiers.isEmpty,
              sessionStore.isCurrent(session.client)
        else { return }
        let tier = draft.requestTier(in: options)
        let codec = draft.requestCodec(in: options)
        let hdr = draft.requestHDR(
            options: options,
            technicalInfo: optionsStore.technicalInfo
        )
        let subtitleTrackId = draft.selectedSubtitleTrackId.flatMap { id in
            choices.contains(where: { $0.id == id }) ? id : nil
        }
        Task {
            let created = await downloads.startDownload(
                itemId: item.id,
                title: item.displayTitle,
                tier: tier,
                videoCodec: codec,
                subtitleTrackId: subtitleTrackId,
                hdr: hdr,
                client: session.client
            )
            if let created {
                createdDownload = created
                downloads.startMonitoring(client: session.client)
            }
        }
    }
}
