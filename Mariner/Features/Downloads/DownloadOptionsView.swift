import MarinerKit
import SwiftUI

/// Download sheet shown from item detail: original passthrough or prepared copy
/// with quality, subtitle burn-in and codec choices from the server. Both
/// choices acknowledge immediately and point to the Downloads manager.
struct DownloadOptionsView: View {
    @MarinerStrings private var strings
    let itemId: String
    let title: String
    let client: MarinerClient
    let item: MediaItem?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(SessionStore.self) private var session
    @Environment(DownloadsStore.self) private var store
    @Environment(PlayerSession.self) private var player: PlayerSession?
    @Environment(\.localItemShellObstructed) private var shellObstructed
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.marinerLayout) private var layout
    @State private var optionsStore = DownloadOptionsStore()
    @State private var selection = DownloadOptionsSelection()
    @State private var showMoreOptions = false
    @State private var requestedCopy: DownloadItem?
    @State private var showDownloads = false
    @State private var didStartDownload = false

    init(
        itemId: String,
        title: String,
        client: MarinerClient,
        item: MediaItem? = nil
    ) {
        self.itemId = itemId
        self.title = title
        self.client = client
        self.item = item
    }

    private var originalID: String { DownloadItem.originalID(for: itemId) }

    private var currentCopy: DownloadItem? {
        guard let requestedCopy else { return nil }
        return store.items.first { $0.id == requestedCopy.id && $0.mediaItemId == itemId }
    }

    private var suppliedMetadata: LocalItemMetadata? {
        guard let item, item.id == itemId else { return nil }
        return LocalItemMetadata(item: item)
    }

    private var metadata: LocalItemMetadata? {
        let fallback = suppliedMetadata
        if let enrichment = session.itemEnrichment {
            return enrichment.metadata(for: itemId, fallback: fallback)
        }
        return fallback
    }

    private var demandAllowed: Bool {
        LocalItemDemandPolicy.allows(
            isCurrentViewer: session.isCurrent(client)
                && !store.isInvalidated
                && !store.authExpired,
            isSurfaceVisible: true,
            isSceneActive: scenePhase == .active,
            isPlayerObstructed: player?.isFullPlayerPresented == true || shellObstructed,
            isSheetObstructed: optionsStore.originalFileURL != nil
        )
    }

    private var resolvedTitle: String? {
        title.trimmedNonEmpty
            ?? item?.displayTitle.trimmedNonEmpty
            ?? optionsStore.itemTitle?.trimmedNonEmpty
    }

    private var copyErrorMessage: String? {
        guard let error = store.errorMessage else { return nil }
        let localMessages = Set(store.localTransfers.values.compactMap(\.message))
        return localMessages.contains(error) ? nil : error
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: layout.density.rowSpacing + 4) {
                    // A list refresh can omit the job just returned by the server.
                    if let copy = currentCopy ?? requestedCopy {
                        copyAcknowledgement(copy)
                    } else {
                        optionsContent
                    }
                }
                .padding(layout.density.screenMargin)
            }
            .localItemMetadataDemand(itemID: itemId, client: client)
            .scrollIndicators(.hidden)
            .marinerScreenBackground()
            .navigationTitle(strings.downloads.dialogTitle)
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(isPresented: $showDownloads) {
                DownloadsView(client: client)
            }
            .onChange(of: showDownloads) { _, showing in
                // Returning after a deletion must not revive the initial receipt.
                if !showing { requestedCopy = currentCopy }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(
                        didStartDownload ? strings.common.close : strings.downloads.cancel
                    ) {
                        dismiss()
                    }
                }
            }
        }
        .environment(\.localItemDemandAllowed, demandAllowed)
        .sheet(
            isPresented: Binding(
                get: { !store.isInvalidated && optionsStore.originalFileURL != nil },
                set: { presented in
                    if !presented, let url = optionsStore.originalFileURL {
                        optionsStore.finishSharing(url)
                    }
                }
            )
        ) {
            if let url = optionsStore.originalFileURL {
                OriginalFileShareView(fileURL: url, onFailure: {
                    optionsStore.finishSharing(url, failed: true)
                }) {
                    optionsStore.finishSharing(url)
                }
                .ignoresSafeArea()
            }
        }
        .task {
            await store.restoreLocalCopies()
            await load()
        }
        .task(id: itemId) {
            if let item, item.id == itemId, session.isCurrent(client) {
                session.itemEnrichment?.seed(item, client: client)
            }
        }
        .onDisappear {
            optionsStore.discardOriginal()
            if didStartDownload {
                Task { await store.refreshIfActive(client: client) }
            }
        }
        .onChange(of: store.isInvalidated) { _, invalidated in
            if invalidated { optionsStore.discardOriginal() }
        }
        .onChange(of: store.authExpired) { _, expired in
            if expired {
                session.handleUnauthorized(for: client)
                dismiss()
            }
        }
        .onChange(of: optionsStore.authExpired) { _, expired in
            if expired {
                session.handleUnauthorized(for: client)
                dismiss()
            }
        }
    }

    private func artworkThumbnail(width: CGFloat, height: CGFloat) -> some View {
        RemoteImage(path: metadata?.cardArtworkPath, client: client)
            .frame(width: width, height: height)
            .modifier(ArtworkFrame())
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var optionsContent: some View {
        if let resolvedTitle {
            HStack(alignment: .center, spacing: MarinerSpacing.md) {
                artworkThumbnail(width: 52, height: 78)
                Text(resolvedTitle)
                    .font(MarinerTypography.sectionTitle)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        if optionsStore.isLoading && optionsStore.options == nil {
            LoadingStateView(label: strings.common.loading)
        } else if let errorMessage = optionsStore.errorMessage, optionsStore.options == nil {
            MarinerMessageView(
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
        Text(strings.downloads.dialogBody)
            .font(MarinerTypography.footnote)
            .foregroundStyle(MarinerPalette.textMuted)
            .fixedSize(horizontal: false, vertical: true)

        if options.tiers.isEmpty, options.original == nil {
            Text(strings.downloads.noOptions)
                .font(MarinerTypography.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
        } else {
            modeCards(options)
                .disabled(optionsStore.isDownloadingOriginal)
            if selection.mode == .original, let original = options.original {
                originalSection(original)
            } else {
                copySection(options)
            }
        }
    }

    private func modeCards(_ options: DownloadOptions) -> some View {
        let recommended = DownloadOptionsSelection.recommendedMode(
            options: options,
            technicalInfo: optionsStore.technicalInfo
        )
        let originalDetail = options.original.map {
            "\($0.filename) · \($0.sizeText)"
        } ?? strings.downloads.originalUnknown
        return VStack(spacing: 10) {
            modeCard(
                mode: .original,
                title: strings.downloads.original,
                icon: "doc.fill",
                detail: originalDetail,
                note: strings.downloads.originalNote,
                recommended: recommended == .original,
                available: options.original != nil,
                options: options
            )
            modeCard(
                mode: .copy,
                title: strings.downloads.downloadCopy,
                icon: "server.rack",
                detail: strings.downloads.saveWhenReady,
                note: nil,
                recommended: recommended == .copy,
                available: !options.tiers.isEmpty,
                options: options
            )
        }
    }

    private func modeCard(
        mode: DownloadMode,
        title: String,
        icon: String,
        detail: String,
        note: String?,
        recommended: Bool,
        available: Bool,
        options: DownloadOptions
    ) -> some View {
        let selected = selection.mode == mode
        return Button {
            guard available else { return }
            selection.selectMode(mode, options: options)
        } label: {
            VStack(alignment: .leading, spacing: MarinerSpacing.xs) {
                HStack(spacing: MarinerSpacing.sm) {
                    Image(systemName: icon)
                        .foregroundStyle(selected ? MarinerPalette.accent : MarinerPalette.textMuted)
                        .accessibilityHidden(true)
                    Text(title)
                        .font(MarinerTypography.bodySemibold)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: MarinerSpacing.sm)
                    if recommended {
                        Text(strings.downloads.recommended)
                            .font(MarinerTypography.captionSemibold)
                            .foregroundStyle(MarinerPalette.accent)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? MarinerPalette.accent : MarinerPalette.textMuted)
                        .accessibilityHidden(true)
                }
                Text(detail)
                    .font(MarinerTypography.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if let note {
                    Text(note)
                        .font(MarinerTypography.caption2)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(MarinerSpacing.compact)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .fill(
                        selected
                            ? MarinerPalette.accent.opacity(0.14)
                            : MarinerPalette.surfaceContainer
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .stroke(
                        selected ? MarinerPalette.accent : MarinerPalette.outlineVariant.opacity(0.35),
                        lineWidth: selected ? 1.5 : 1
                    )
            )
            .opacity(available ? 1 : 0.55)
        }
        .buttonStyle(.plain)
        .disabled(!available)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            [title, recommended ? strings.downloads.recommended : nil, detail, note]
                .compactMap { $0 }
                .joined(separator: ", ")
        )
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private func originalSection(_ original: DownloadOriginal) -> some View {
        let storedItem = store.items.first { $0.id == originalID }
        let savedURL = storedItem.flatMap { store.currentLocalFileURL(for: $0) }
        let saved = savedURL == nil ? nil : storedItem
        let validation = saved.map { store.playbackValidationState(for: $0) } ?? .notChecked
        DownloadOriginalSectionView(
            storedItem: storedItem,
            savedItem: saved,
            savedURL: savedURL,
            transfer: store.localTransfers[originalID],
            playbackValidation: validation,
            isStagingExport: optionsStore.isDownloadingOriginal,
            exportTransfer: optionsStore.originalTransfer,
            exportErrorMessage: optionsStore.originalErrorMessage,
            title: resolvedTitle ?? title,
            onSave: { startOriginal(original) },
            onCancelSave: { item in store.cancelSave(item) },
            onExport: { exportOriginal(original, savedFileURL: savedURL) },
            onCancelExport: { optionsStore.discardOriginal() },
            onViewDownloads: { showDownloads = true },
            onClose: { dismiss() }
        )
        .task(id: saved.flatMap { store.localCopyToken(for: $0) }) {
            if let saved {
                await store.validatePlaybackIfNeeded(for: saved)
            }
        }
    }

    @ViewBuilder
    private func copySection(_ options: DownloadOptions) -> some View {
        let choices = DownloadSubtitleChoice.choices(from: optionsStore.tracks)
        let effectiveCodec = options.codecs.first { $0.videoCodec == selection.videoCodec }
            ?? options.codecs.first
        if options.tiers.isEmpty {
            Text(strings.downloads.noOptions)
                .font(MarinerTypography.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
        } else {
            labeledPicker(strings.downloads.quality) {
                Picker(strings.downloads.quality, selection: $selection.tier) {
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

        if !choices.isEmpty {
            labeledPicker(strings.downloads.subtitleTrack) {
                Picker(strings.downloads.subtitleTrack, selection: $selection.subtitleTrackId) {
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
                showMoreOptions.toggle()
            } label: {
                Label(
                    strings.downloads.moreOptions,
                    systemImage: showMoreOptions ? "chevron.up" : "chevron.down"
                )
                .font(MarinerTypography.footnoteSemibold)
                .foregroundStyle(MarinerPalette.accent)
                .frame(minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(strings.downloads.moreOptions)
        }

        if showMoreOptions && options.codecs.count > 1 {
            labeledPicker(strings.downloads.codec) {
                Picker(strings.downloads.codec, selection: $selection.videoCodec) {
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

        if let error = copyErrorMessage {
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
            startCopy(options)
        } label: {
            HStack(spacing: MarinerSpacing.sm) {
                if store.isStartingDownload {
                    ProgressView()
                        .tint(MarinerPalette.onPrimary)
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: "gearshape.2.fill")
                        .accessibilityHidden(true)
                }
                Text(store.isStartingDownload ? strings.downloads.starting : strings.downloads.start)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(PrimaryButtonStyle())
        .disabled(store.isStartingDownload || options.tiers.isEmpty)
        .accessibilityLabel(
            store.isStartingDownload ? strings.downloads.starting : strings.downloads.start
        )
    }

    private func copyAcknowledgement(_ download: DownloadItem) -> some View {
        let phase = DownloadServerPhase(status: download.status)
        let details = [download.tierName.trimmedNonEmpty?.uppercased(), download.formatLabel.trimmedNonEmpty]
            .compactMap { $0 }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: MarinerSpacing.md) {
            HStack(alignment: .top, spacing: MarinerSpacing.md) {
                artworkThumbnail(width: 52, height: 78)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: MarinerSpacing.xs) {
                        Image(systemName: phase?.preparationSymbol ?? "server.rack")
                            .font(MarinerTypography.iconHeadline)
                            .foregroundStyle(phase?.preparationTint ?? MarinerPalette.textMuted)
                            .accessibilityHidden(true)
                        Text(phase?.statusText(strings: strings) ?? strings.downloads.serverStageLabel)
                            .font(MarinerTypography.heading)
                            .foregroundStyle(MarinerPalette.textFoam)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text(resolvedTitle ?? download.title)
                        .font(MarinerTypography.subheadline)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !details.isEmpty {
                Text(details)
                    .font(MarinerTypography.footnote)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let progress = download.progress?.fraction, phase == .preparing || phase == .queued {
                ProgressView(value: progress)
                    .tint(MarinerPalette.accent)
                    .accessibilityLabel(strings.downloads.serverProgressLabel)
            }
            Text(copyGuidance(download, phase: phase))
                .font(MarinerTypography.footnote)
                .foregroundStyle(MarinerPalette.textFoam)
                .fixedSize(horizontal: false, vertical: true)
            Button(strings.downloads.viewDownloads) {
                showDownloads = true
            }
            .buttonStyle(PrimaryButtonStyle())
            .accessibilityLabel(strings.downloads.viewDownloads)
        }
        .padding(layout.density.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(MarinerPalette.accent.opacity(0.35), lineWidth: 1)
        )
    }

    private func copyGuidance(_ download: DownloadItem, phase: DownloadServerPhase?) -> String {
        guard let phase else { return strings.downloads.findInDownloads }
        if phase == .ready {
            if store.isSaved(download) { return strings.downloads.savedOnDevice }
            switch store.localTransfers[download.id]?.phase {
            case .saving: return strings.downloads.savingToDevice
            case .failed: return strings.downloads.transferFailed
            case .cancelled: return strings.downloads.saveCancelled
            case nil: break
            }
        }
        return phase.manualSaveGuidance(strings: strings)
    }

    private func labeledPicker<Content: View>(
        _ label: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(MarinerTypography.captionSemibold)
                .foregroundStyle(MarinerPalette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(MarinerSpacing.compact)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
        )
    }

    private func load() async {
        await optionsStore.load(
            itemId: itemId,
            client: client,
            includeTitle: title.trimmedNonEmpty == nil
        )
        guard let loaded = optionsStore.options else { return }
        selection.normalize(
            options: loaded,
            tracks: optionsStore.tracks,
            technicalInfo: optionsStore.technicalInfo
        )
    }

    private func startOriginal(_ original: DownloadOriginal) {
        guard !store.isInvalidated else { return }
        if let item = store.startOriginalDownload(
            itemId: itemId,
            title: resolvedTitle ?? title,
            original: original,
            client: client
        ) {
            didStartDownload = true
            _ = item
        }
    }

    private func exportOriginal(
        _ original: DownloadOriginal,
        savedFileURL: URL?
    ) {
        guard !store.isInvalidated else { return }
        optionsStore.prepareOriginal(
            itemId: itemId,
            original: original,
            client: client,
            savedFileURL: savedFileURL
        )
    }

    private func startCopy(_ options: DownloadOptions) {
        guard !store.isStartingDownload,
              !options.tiers.isEmpty,
              let tier = selection.requestTier(in: options),
              let codec = selection.requestCodec(in: options)
        else { return }
        let subtitleTrackId = selection.requestSubtitleTrackId(in: optionsStore.tracks)
        Task {
            let created = await store.startDownload(
                itemId: itemId,
                title: title,
                tier: tier,
                videoCodec: codec,
                subtitleTrackId: subtitleTrackId,
                client: client
            )
            if let created {
                requestedCopy = created
                didStartDownload = true
            }
        }
    }

}
