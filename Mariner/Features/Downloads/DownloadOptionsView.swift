import MarinerKit
import SwiftUI

/// Download sheet shown from item detail: quality tier and codec come from the
/// server's options endpoint; defaults mirror the server (`720p` / H.264).
struct DownloadOptionsView: View {
    @MarinerStrings private var strings
    let itemId: String
    let title: String
    let client: MarinerClient
    @Environment(\.dismiss) private var dismiss
    @Environment(SessionStore.self) private var session
    @Environment(DownloadsStore.self) private var store
    @State private var optionsStore = DownloadOptionsStore()
    @State private var selectedTier: String?
    @State private var selectedCodec: String?
    @State private var isStarting = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(title)
                        .font(MarinerTypography.bodySemibold)
                        .foregroundStyle(MarinerPalette.textFoam)

                    if optionsStore.isLoading && optionsStore.options == nil {
                        LoadingStateView(label: strings.common.loading)
                    } else if let errorMessage = optionsStore.errorMessage, optionsStore.options == nil {
                        MarinerMessageView(
                            title: strings.downloads.couldNotLoad,
                            message: errorMessage,
                            actionTitle: strings.common.tryAgain,
                            action: { Task { await load() } }
                        )
                    } else if let options = optionsStore.options {
                        optionRows(options)
                        if let error = store.errorMessage {
                            Text(error)
                                .font(.footnote)
                                .foregroundStyle(MarinerPalette.error)
                        }
                        Button {
                            startDownload()
                        } label: {
                            HStack(spacing: 8) {
                                if isStarting {
                                    ProgressView().tint(MarinerPalette.onPrimary)
                                }
                                Text(strings.downloads.start)
                            }
                        }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(isStarting)
                    }
                }
                .padding(MarinerSpacing.xl)
            }
            .scrollIndicators(.hidden)
            .marinerScreenBackground()
            .navigationTitle(strings.downloads.options)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(strings.downloads.cancel) { dismiss() }
                }
            }
        }
        .task { await load() }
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
    private func optionRows(_ options: DownloadOptions) -> some View {
        if let original = options.original {
            VStack(alignment: .leading, spacing: 4) {
                Text(strings.downloads.original)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(MarinerPalette.textMuted)
                Text(original.filename)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(MarinerPalette.textFoam)
                    .lineLimit(2)
                Text(original.sizeText)
                    .font(.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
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

        if !options.tiers.isEmpty {
            labeledPicker(strings.downloads.quality) {
                Picker(strings.downloads.quality, selection: $selectedTier) {
                    ForEach(options.tiers) { tier in
                        Text("\(tier.name) · \(tier.resolutionLabel)")
                            .tag(Optional(tier.name))
                    }
                }
                .pickerStyle(.menu)
                .tint(MarinerPalette.accent)
            }
        }

        if !options.codecs.isEmpty {
            labeledPicker(strings.downloads.codec) {
                Picker(strings.downloads.codec, selection: $selectedCodec) {
                    ForEach(options.codecs) { codec in
                        Text(codec.label)
                            .tag(Optional(codec.videoCodec))
                    }
                }
                .pickerStyle(.menu)
                .tint(MarinerPalette.accent)
            }
        }

        if options.tiers.isEmpty, options.codecs.isEmpty, options.original == nil {
            Text(strings.downloads.noOptions)
                .font(.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
        }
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
        selectedTier = loaded.tiers.first(where: { $0.name.lowercased() == "720p" })?.name
            ?? loaded.tiers.first?.name
        selectedCodec = loaded.codecs.first(where: { $0.videoCodec.lowercased() == "h264" })?.videoCodec
            ?? loaded.codecs.first?.videoCodec
    }

    private func startDownload() {
        guard !isStarting else { return }
        isStarting = true
        Task {
            let created = await store.startDownload(
                itemId: itemId,
                title: title,
                tier: selectedTier,
                videoCodec: selectedCodec,
                client: client
            )
            isStarting = false
            if created != nil {
                dismiss()
            }
        }
    }
}
