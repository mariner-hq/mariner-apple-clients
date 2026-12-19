import MarinerKit
import SwiftUI
import UIKit

/// Download sheet shown from item detail: original passthrough or prepared copy
/// with quality, subtitle burn-in and codec choices from the server.
struct DownloadOptionsView: View {
    @MarinerStrings private var strings
    let itemId: String
    let title: String
    let client: MarinerClient
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(SessionStore.self) private var session
    @Environment(DownloadsStore.self) private var store
    @State private var optionsStore = DownloadOptionsStore()
    @State private var selectedMode: DownloadMode = .copy
    @State private var selectedTier: String?
    @State private var selectedCodec: String?
    @State private var selectedSubtitleTrackId: String?
    @State private var showMoreOptions = false
    @State private var createdDownload: DownloadItem?
    @State private var showDownloads = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(title)
                        .font(MarinerTypography.bodySemibold)
                        .foregroundStyle(MarinerPalette.textFoam)

                    if let createdDownload {
                        successView(createdDownload)
                    } else if optionsStore.isLoading && optionsStore.options == nil {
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
                            .font(.subheadline)
                            .foregroundStyle(MarinerPalette.textMuted)
                    }
                }
                .padding(MarinerSpacing.xl)
            }
            .scrollIndicators(.hidden)
            .marinerScreenBackground()
            .navigationTitle(strings.downloads.dialogTitle)
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(isPresented: $showDownloads) {
                DownloadsView(client: client)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(createdDownload == nil ? strings.downloads.cancel : strings.common.close) {
                        dismiss()
                    }
                }
            }
        }
        .sheet(
            isPresented: Binding(
                get: { optionsStore.originalFileURL != nil },
                set: { presented in
                    if !presented { optionsStore.discardOriginal() }
                }
            ),
            onDismiss: { optionsStore.discardOriginal() }
        ) {
            if let url = optionsStore.originalFileURL {
                OriginalFileShareView(fileURL: url) {
                    optionsStore.discardOriginal()
                }
                .ignoresSafeArea()
            }
        }
        .task { await load() }
        .onDisappear { optionsStore.discardOriginal() }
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

    @ViewBuilder
    private func loadedContent(_ options: DownloadOptions) -> some View {
        Text(strings.downloads.dialogBody)
            .font(.footnote)
            .foregroundStyle(MarinerPalette.textMuted)
            .fixedSize(horizontal: false, vertical: true)

        if options.tiers.isEmpty, options.original == nil {
            Text(strings.downloads.noOptions)
                .font(.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
        } else {
            modeCards(options)
            if selectedMode == .original, let original = options.original {
                originalSection(original)
            } else {
                copySection(options)
            }
        }
    }

    private func recommendedMode(for options: DownloadOptions) -> DownloadMode {
        if options.original == nil { return .copy }
        if options.tiers.isEmpty { return .original }
        return DownloadMode.recommended(for: optionsStore.technicalInfo)
    }

    private func modeCards(_ options: DownloadOptions) -> some View {
        let recommended = recommendedMode(for: options)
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
                available: options.original != nil
            )
            modeCard(
                mode: .copy,
                title: strings.downloads.downloadCopy,
                icon: "arrow.down.circle.fill",
                detail: strings.downloads.copyNote,
                note: nil,
                recommended: recommended == .copy,
                available: !options.tiers.isEmpty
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
        available: Bool
    ) -> some View {
        let selected = selectedMode == mode
        return Button {
            guard available else { return }
            selectedMode = mode
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: MarinerSpacing.sm) {
                    Image(systemName: icon)
                        .foregroundStyle(selected ? MarinerPalette.accent : MarinerPalette.textMuted)
                        .accessibilityHidden(true)
                    Text(title)
                        .font(MarinerTypography.bodySemibold)
                        .foregroundStyle(MarinerPalette.textFoam)
                    Spacer(minLength: MarinerSpacing.sm)
                    if recommended {
                        Text(strings.downloads.recommended)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(MarinerPalette.accent)
                    }
                }
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                if let note {
                    Text(note)
                        .font(.caption2)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(MarinerSpacing.compact)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .fill(selected ? MarinerPalette.accent.opacity(0.12) : MarinerPalette.surfaceContainer)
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
        VStack(alignment: .leading, spacing: 12) {
            if optionsStore.isDownloadingOriginal {
                HStack(spacing: MarinerSpacing.md) {
                    ProgressView()
                        .tint(MarinerPalette.accent)
                    Text(strings.downloads.preparingOriginal)
                        .font(.footnote)
                        .foregroundStyle(MarinerPalette.textMuted)
                    Spacer(minLength: 8)
                    Button(strings.downloads.cancel) {
                        optionsStore.discardOriginal()
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(MarinerPalette.textFoam)
                    .frame(minHeight: 44)
                }
                .padding(MarinerSpacing.compact)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                        .fill(MarinerPalette.surfaceContainer)
                )
            } else {
                Button {
                    optionsStore.prepareOriginal(
                        itemId: itemId,
                        original: original,
                        client: client
                    )
                } label: {
                    Label(strings.downloads.saveOriginal, systemImage: "square.and.arrow.up")
                }
                .buttonStyle(PrimaryButtonStyle())
            }

            if let error = optionsStore.originalErrorMessage {
                VStack(alignment: .leading, spacing: 2) {
                    Text(strings.downloads.originalFailed)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(MarinerPalette.error)
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(MarinerPalette.error)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    @ViewBuilder
    private func copySection(_ options: DownloadOptions) -> some View {
        let choices = DownloadSubtitleChoice.choices(from: optionsStore.tracks)
        let effectiveCodec = options.codecs.first { $0.videoCodec == selectedCodec } ?? options.codecs.first
        let recommended = recommendedMode(for: options)

        if options.tiers.isEmpty {
            Text(strings.downloads.noOptions)
                .font(.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
        } else {
            labeledPicker(strings.downloads.quality) {
                Picker(strings.downloads.quality, selection: $selectedTier) {
                    ForEach(options.tiers) { tier in
                        Text(strings.downloadTierOption(tier))
                            .tag(Optional(tier.name))
                    }
                }
                .pickerStyle(.menu)
                .tint(MarinerPalette.accent)
            }
        }

        if !choices.isEmpty {
            labeledPicker(strings.downloads.subtitleTrack) {
                Picker(strings.downloads.subtitleTrack, selection: $selectedSubtitleTrackId) {
                    Text(strings.downloads.subtitlesNone)
                        .tag(Optional<String>.none)
                    ForEach(choices) { choice in
                        Text(choice.label(locale: locale, burnInLabel: strings.downloads.subtitleBurnIn))
                            .tag(Optional(choice.id))
                    }
                }
                .pickerStyle(.menu)
                .tint(MarinerPalette.accent)
            }
        } else if optionsStore.isLoadingTracks && optionsStore.tracksErrorMessage == nil {
            HStack(spacing: MarinerSpacing.sm) {
                ProgressView()
                    .controlSize(.small)
                    .tint(MarinerPalette.accent)
                Text(strings.common.loading)
                    .font(.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
            }
            .frame(minHeight: 32)
        }

        if let tracksError = optionsStore.tracksErrorMessage {
            VStack(alignment: .leading, spacing: 2) {
                Text(strings.downloads.tracksFailed)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(MarinerPalette.error)
                Text(tracksError)
                    .font(.caption)
                    .foregroundStyle(MarinerPalette.error)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        }

        if let effectiveCodec {
            if effectiveCodec.hardware {
                Text(strings.downloads.hardwareNote)
                    .font(.caption)
                    .foregroundStyle(MarinerPalette.accent)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !effectiveCodec.isH264 {
                Label(strings.downloads.codecWarning, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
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
                .font(.footnote.weight(.semibold))
                .foregroundStyle(MarinerPalette.accent)
                .frame(minHeight: 44, alignment: .leading)
            }
            .buttonStyle(.plain)
        }

        if showMoreOptions && options.codecs.count > 1 {
            labeledPicker(strings.downloads.codec) {
                Picker(strings.downloads.codec, selection: $selectedCodec) {
                    ForEach(options.codecs) { codec in
                        Text(strings.downloadCodecLabel(codec))
                            .tag(Optional(codec.videoCodec))
                    }
                }
                .pickerStyle(.menu)
                .tint(MarinerPalette.accent)
            }
        }

        if let error = store.errorMessage {
            VStack(alignment: .leading, spacing: 2) {
                Text(strings.downloads.failed)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(MarinerPalette.error)
                Text(error)
                    .font(.caption)
                    .foregroundStyle(MarinerPalette.error)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        }

        Button {
            startCopy()
        } label: {
            HStack(spacing: MarinerSpacing.sm) {
                if store.isStartingDownload {
                    ProgressView()
                        .tint(MarinerPalette.onPrimary)
                } else if recommended == .copy {
                    Image(systemName: "arrow.down.circle.fill")
                        .accessibilityHidden(true)
                }
                Text(store.isStartingDownload ? strings.downloads.starting : strings.downloads.start)
            }
        }
        .buttonStyle(PrimaryButtonStyle())
        .disabled(store.isStartingDownload || options.tiers.isEmpty)
    }

    private func successView(_ download: DownloadItem) -> some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.lg) {
            HStack(spacing: MarinerSpacing.md) {
                Image(systemName: "checkmark.circle.fill")
                    .font(MarinerTypography.iconTitle2)
                    .foregroundStyle(MarinerPalette.accent)
                    .accessibilityHidden(true)
                Text(strings.downloads.complete)
                    .font(MarinerTypography.heading)
                    .foregroundStyle(MarinerPalette.textFoam)
            }
            Text(title)
                .font(MarinerTypography.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            Text(strings.downloadStatus(download.status))
                .font(.caption)
                .foregroundStyle(MarinerPalette.textMuted)

            Button(strings.downloads.viewDownloads) {
                showDownloads = true
            }
            .buttonStyle(PrimaryButtonStyle())
            .frame(minHeight: 44)

            Button(strings.common.close) {
                dismiss()
            }
            .buttonStyle(SecondaryButtonStyle())
            .frame(minHeight: 44)
        }
        .padding(MarinerSpacing.lg)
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

    private func labeledPicker<Content: View>(
        _ label: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(MarinerPalette.textMuted)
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
        await optionsStore.load(itemId: itemId, client: client)
        guard let loaded = optionsStore.options else { return }
        if selectedTier == nil || !loaded.tiers.contains(where: { $0.name == selectedTier }) {
            selectedTier = loaded.tiers.first(where: { $0.name.lowercased() == "720p" })?.name
                ?? loaded.tiers.first?.name
        }
        if selectedCodec == nil || !loaded.codecs.contains(where: { $0.videoCodec == selectedCodec }) {
            selectedCodec = loaded.codecs.first(where: { $0.videoCodec.lowercased() == "h264" })?.videoCodec
                ?? loaded.codecs.first?.videoCodec
        }
        let choices = DownloadSubtitleChoice.choices(from: optionsStore.tracks)
        if let selectedSubtitleTrackId, !choices.contains(where: { $0.id == selectedSubtitleTrackId }) {
            self.selectedSubtitleTrackId = nil
        }
        if loaded.original == nil {
            selectedMode = .copy
        } else if loaded.tiers.isEmpty {
            selectedMode = .original
        }
    }

    private func startCopy() {
        guard !store.isStartingDownload, let options = optionsStore.options, !options.tiers.isEmpty else {
            return
        }
        let tier = options.tiers.first(where: { $0.name == selectedTier })?.name
            ?? options.tiers.first?.name
        let codec = options.codecs.first(where: { $0.videoCodec == selectedCodec })?.videoCodec
            ?? options.codecs.first?.videoCodec
        Task {
            let created = await store.startDownload(
                itemId: itemId,
                title: title,
                tier: tier,
                videoCodec: codec,
                subtitleTrackId: selectedSubtitleTrackId,
                client: client
            )
            if let created {
                createdDownload = created
            }
        }
    }
}

/// Native share/save sheet for the staged original file. The parent removes
/// the temporary file when the sheet dismisses or the activity completes.
private struct OriginalFileShareView: UIViewControllerRepresentable {
    let fileURL: URL
    let onDismiss: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onDismiss: onDismiss)
    }

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [fileURL], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in
            context.coordinator.onDismiss()
        }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {
        context.coordinator.onDismiss = onDismiss
    }

    final class Coordinator {
        var onDismiss: () -> Void

        init(onDismiss: @escaping () -> Void) {
            self.onDismiss = onDismiss
        }
    }
}
