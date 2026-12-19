import MarinerKit
import SwiftUI

/// Lists watch parties the viewer can join. Rooms are created from a title's
/// detail page or joined here.
struct PartiesView: View {
    @MarinerStrings private var strings
    let client: MarinerClient
    @Environment(SessionStore.self) private var session
    @State private var store = PartiesStore()

    var body: some View {
        MarinerStateScrollView(isStandaloneState: store.summaries.isEmpty) {
            content
                .padding(.horizontal, MarinerSpacing.xl)
                .padding(.top, MarinerSpacing.sm)
                .padding(.bottom, 32)
                .marinerContentWidth()
        }
        .marinerScreenBackground()
        .marinerDetailChrome(title: strings.party.title)
        .task { await store.load(client: client) }
        .onChange(of: store.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
    }

    @ViewBuilder
    private var content: some View {
        if store.isLoading && store.summaries.isEmpty {
            LoadingStateView(label: strings.common.loading)
        } else if let error = store.errorMessage, store.summaries.isEmpty {
            MarinerMessageView(
                title: strings.party.couldNotLoad,
                message: error,
                actionTitle: strings.common.tryAgain,
                action: { Task { await store.load(client: client) } }
            )
        } else if store.summaries.isEmpty {
            MarinerMessageView(
                title: strings.party.emptyTitle,
                message: strings.party.emptyMessage
            )
        } else {
            VStack(spacing: 10) {
                ForEach(store.summaries) { summary in
                    NavigationLink(value: AppRoute.party(id: summary.id)) {
                        HStack(spacing: 12) {
                            RemoteImage(path: summary.posterUrl, client: client)
                                .frame(width: 80, height: 120)
                                .modifier(ArtworkFrame())
                            VStack(alignment: .leading, spacing: 4) {
                                Text(summary.itemTitle)
                                    .font(MarinerTypography.bodySemibold)
                                    .foregroundStyle(MarinerPalette.textFoam)
                                    .lineLimit(2)
                                HStack(spacing: 6) {
                                    PartyAvatarView(
                                        name: summary.createdByName,
                                        avatarKey: summary.createdByAvatarKey,
                                        client: client,
                                        size: 22
                                    )
                                    Text(strings.partyStartedBy(summary.createdByName))
                                        .font(.caption)
                                        .foregroundStyle(MarinerPalette.textMuted)
                                        .lineLimit(1)
                                }
                                HStack(spacing: 8) {
                                    Text(summary.isLive ? strings.party.live : strings.party.lobby)
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(summary.isLive ? MarinerPalette.onPrimary : MarinerPalette.textFoam)
                                        .padding(.horizontal, MarinerSpacing.sm)
                                        .padding(.vertical, 3)
                                        .background(
                                            Capsule().fill(
                                                summary.isLive
                                                    ? MarinerPalette.accent
                                                    : MarinerPalette.surfaceContainerHigh
                                            )
                                        )
                                    HStack(spacing: 4) {
                                        Image(systemName: "person.2.fill")
                                            .font(.caption2)
                                            .accessibilityHidden(true)
                                        Text("\(summary.seatCount)")
                                            .font(.caption)
                                    }
                                    .foregroundStyle(MarinerPalette.textMuted)
                                    .accessibilityElement(children: .ignore)
                                    .accessibilityLabel(strings.partyWatching(summary.seatCount))
                                }
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.forward")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(MarinerPalette.textMuted)
                                .accessibilityHidden(true)
                        }
                        .padding(.vertical, MarinerSpacing.sm)
                        .contentShape(Rectangle())
                        .accessibilityElement(children: .combine)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}


/// Circular party avatar using the server-served built-in avatar art with an
/// initials fallback. The surrounding row supplies the accessible name.
struct PartyAvatarView: View {
    let name: String
    let avatarKey: String?
    let client: MarinerClient
    var size: CGFloat = 36

    private var initials: String {
        let parts = name.split(whereSeparator: \.isWhitespace).prefix(2)
        let letters = parts.compactMap { $0.first.map { String($0).uppercased() } }.joined()
        return letters.isEmpty ? "?" : letters
    }

    var body: some View {
        let key = avatarKey?.trimmedNonEmpty
        Group {
            if let key {
                RemoteImage(
                    path: "/avatars/\(key).webp",
                    client: client,
                    placeholder: .initials(initials)
                )
            } else {
                InitialsAvatarView(initials: initials)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(
            Circle().stroke(MarinerPalette.outlineVariant.opacity(0.5), lineWidth: 1)
        )
        .accessibilityHidden(true)
    }
}

/// Rising reaction emoji overlay; the persistent chat line remains the record.
struct PartyReactionFlyOver: View {
    let reactions: [PartyReactionBurst]

    var body: some View {
        HStack(spacing: 14) {
            ForEach(reactions) { reaction in
                PartyReactionEmoji(emoji: reaction.emoji)
                    .id(reaction.id)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct PartyReactionEmoji: View {
    let emoji: String
    @State private var risen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        Text(emoji)
            .font(MarinerTypography.iconHero)
            .offset(y: risen ? -64 : 0)
            .opacity(risen ? 0 : 1)
            .onAppear {
                guard !reduceMotion, layout.motion.allowsMotion else { return }
                withAnimation(
                    layout.motion.animation(
                        .easeOut(duration: PartyChatPolicy.reactionVisibleSeconds),
                        reduceMotion: reduceMotion
                    )
                ) {
                    risen = true
                }
            }
    }
}

/// Room chat sheet: message ring, paced composer and the server's reaction strip.
struct PartyChatView: View {
    @MarinerStrings private var strings
    let model: PartyLivePlayerModel
    let myUserId: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.marinerLayout) private var layout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var draft = ""

    private var reactions: [String] { PartyChatPolicy.reactionEmojis }
    private let columns = [GridItem(.adaptive(minimum: 44), spacing: 8)]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            if let messages = model.detail?.recentChat, !messages.isEmpty {
                                ForEach(messages) { message in
                                    messageRow(message)
                                        .id(message.id)
                                }
                            } else {
                                Text(strings.party.chatEmptyRoom)
                                    .font(MarinerTypography.subheadline)
                                    .foregroundStyle(MarinerPalette.textMuted)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(MarinerSpacing.sm)
                            }
                        }
                        .padding(MarinerSpacing.lg)
                    }
                    .onChange(of: model.detail?.recentChat.last?.id) { _, id in
                        if let id {
                            withAnimation(layout.motion.animation(.easeOut(duration: 0.2), reduceMotion: reduceMotion)) {
                                proxy.scrollTo(id, anchor: .bottom)
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden)

                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(reactions, id: \.self) { emoji in
                        Button {
                            Task { await model.sendReaction(emoji) }
                        } label: {
                            Text(emoji)
                                .font(.title3)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(strings.partyChatReactWith(emoji))
                    }
                }
                .padding(.horizontal, MarinerSpacing.md)
                .padding(.vertical, 6)

                if model.chatSendFailed {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(MarinerTypography.caption)
                            .accessibilityHidden(true)
                        Text(strings.party.chatSendFailed)
                            .font(MarinerTypography.caption)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(MarinerPalette.error)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, MarinerSpacing.md)
                    .padding(.bottom, 4)
                    .accessibilityElement(children: .combine)
                }

                HStack(spacing: 8) {
                    TextField(strings.party.chatPlaceholder, text: $draft, axis: .vertical)
                        .lineLimit(1...4)
                        .textFieldStyle(.plain)
                        .onChange(of: draft) { _, value in
                            let clamped = PartyChatPolicy.clampedDraft(value)
                            if clamped != value { draft = clamped }
                        }
                        .onSubmit { send() }
                        .submitLabel(.send)
                        .padding(.horizontal, MarinerSpacing.md)
                        .padding(.vertical, MarinerSpacing.ten)
                        .frame(minHeight: 44)
                        .background(
                            RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                                .fill(MarinerPalette.surfaceContainer)
                        )
                    Button {
                        send()
                    } label: {
                        Group {
                            if model.isSendingChat {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Text(strings.party.send)
                            }
                        }
                        .frame(minWidth: 44, minHeight: 44)
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel(strings.party.send)
                }
                .padding(MarinerSpacing.md)
            }
            .marinerScreenBackground()
            .navigationTitle(strings.party.chatTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(strings.common.close) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func messageRow(_ message: PartyChatMessage) -> some View {
        let mine = message.userId == myUserId
        let label = mine ? strings.party.you : message.displayName
        return HStack(alignment: .top, spacing: 8) {
            PartyAvatarView(
                name: message.displayName,
                avatarKey: message.avatarKey,
                client: model.client,
                size: 28
            )
            if message.kind == "reaction" {
                Text(strings.partyChatReactedLine(label, message.body))
                    .font(MarinerTypography.subheadline)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(label)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(mine ? MarinerPalette.textMuted : MarinerPalette.accent)
                    Text(message.body)
                        .font(.subheadline)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(MarinerSpacing.ten)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .accessibilityElement(children: .combine)
    }

    private func send() {
        let text = draft
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        draft = ""
        Task {
            let sent = await model.sendChat(text)
            if !sent, draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                draft = text
            }
        }
    }
}

/// In-party settings: honest read-only quality/speed explanations and the
/// shared embedded subtitle burn-in picker with explicit clear.
struct PartySettingsSheet: View {
    @MarinerStrings private var strings
    let model: PartyLivePlayerModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: layout.density.detailSpacing) {
                    infoSection(
                        title: strings.player.quality,
                        note: strings.party.qualityNote,
                        symbol: "slider.horizontal.3"
                    )
                    infoSection(
                        title: strings.player.playbackSpeed,
                        note: strings.party.speedNote,
                        symbol: "speedometer"
                    )
                    subtitlesSection
                }
                .padding(.horizontal, layout.density.screenMargin)
                .padding(.vertical, layout.density.rowSpacing)
                .frame(maxWidth: 640, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .marinerScreenBackground()
            .navigationTitle(strings.player.settings)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(strings.common.close) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func infoSection(title: String, note: String, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            Text(title)
                .font(MarinerTypography.heading)
                .foregroundStyle(MarinerPalette.textFoam)
                .accessibilityAddTraits(.isHeader)
            HStack(alignment: .top, spacing: MarinerSpacing.sm) {
                Image(systemName: symbol)
                    .font(MarinerTypography.footnoteSemibold)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .accessibilityHidden(true)
                Text(note)
                    .font(MarinerTypography.footnote)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(layout.density.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .fill(MarinerPalette.surfaceContainer)
            )
        }
    }

    private var subtitlesSection: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            Text(strings.player.subtitles)
                .font(MarinerTypography.heading)
                .foregroundStyle(MarinerPalette.textFoam)
                .accessibilityAddTraits(.isHeader)
            Text(strings.party.sharedSubtitlesNote)
                .font(MarinerTypography.footnote)
                .foregroundStyle(MarinerPalette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            switch model.subtitleDiscoveryPhase {
            case .idle, .loading:
                HStack(spacing: MarinerSpacing.sm) {
                    ProgressView()
                        .tint(MarinerPalette.accent)
                    Text(strings.player.subtitleLoading)
                        .font(MarinerTypography.footnote)
                        .foregroundStyle(MarinerPalette.textMuted)
                }
                .frame(minHeight: 44, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(strings.player.subtitleLoading)
            case .failed:
                VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                    Text(strings.player.subtitleDiscoveryFailed)
                        .font(MarinerTypography.footnote)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(strings.common.tryAgain) {
                        model.retrySharedSubtitleTracks()
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .accessibilityLabel("\(strings.common.tryAgain), \(strings.player.subtitleDiscoveryFailed)")
                }
            case .loaded:
                if model.burnableSubtitleTracks.isEmpty {
                    Text(strings.party.sharedSubtitlesNone)
                        .font(MarinerTypography.footnote)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    loadedTracks
                }
            }
        }
    }

    private var loadedTracks: some View {
        let selected = model.effectiveSharedBurnTrackId
        return VStack(alignment: .leading, spacing: MarinerSpacing.xs + 2) {
            Button {
                Task { await model.clearSharedBurn() }
            } label: {
                trackRow(
                    title: strings.player.subtitlesOff,
                    detail: nil,
                    badges: [],
                    selected: selected == nil
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(strings.player.subtitlesOff)
            .accessibilityAddTraits(selected == nil ? .isSelected : [])
            .disabled(!model.burnTracker.shouldSendClear(currentSharedTrackId: model.sharedBurnTrackId)
                && selected == nil)

            ForEach(model.burnableSubtitleTracks) { track in
                let isSelected = selected == track.id
                Button {
                    Task { await model.selectSharedBurnTrack(track.id) }
                } label: {
                    trackRow(
                        title: track.label,
                        detail: trackDetail(track),
                        badges: trackBadges(track),
                        selected: isSelected
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    trackAccessibilityLabel(track: track, detail: trackDetail(track), badges: trackBadges(track))
                )
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }

            if model.burnTracker.isPending {
                HStack(spacing: MarinerSpacing.sm) {
                    ProgressView()
                        .tint(MarinerPalette.accent)
                    Text(strings.party.sharedSubtitlesUpdating)
                        .font(MarinerTypography.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, MarinerSpacing.xs)
                .frame(minHeight: 44, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(strings.party.sharedSubtitlesUpdating)
            }

            if model.burnRequestFailed {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(MarinerTypography.caption)
                        .accessibilityHidden(true)
                    Text(strings.party.sharedSubtitlesFailed)
                        .font(MarinerTypography.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(MarinerPalette.error)
                .padding(.horizontal, MarinerSpacing.xs)
                .accessibilityElement(children: .combine)
            }

            if model.sharedBurnTrackId != nil, !model.burnTracker.isClearing {
                Button(strings.party.sharedSubtitlesClear) {
                    Task { await model.clearSharedBurn() }
                }
                .buttonStyle(SecondaryButtonStyle())
                .frame(maxWidth: .infinity, alignment: .leading)
                .disabled(model.burnTracker.isPending)
            }
        }
    }

    private func trackDetail(_ track: SubtitleTrack) -> String? {
        guard track.title?.trimmedNonEmpty != nil,
              let language = track.language?.trimmedNonEmpty
        else { return nil }
        return language.uppercased()
    }

    private func trackBadges(_ track: SubtitleTrack) -> [String] {
        var badges: [String] = []
        if track.forced { badges.append(strings.player.subtitleForced) }
        if track.hearingImpaired { badges.append(strings.player.subtitleSdh) }
        return badges
    }

    private func trackAccessibilityLabel(
        track: SubtitleTrack,
        detail: String?,
        badges: [String]
    ) -> String {
        var parts = [track.label]
        if let detail { parts.append(detail) }
        parts.append(contentsOf: badges)
        return parts.joined(separator: ", ")
    }

    private func trackRow(
        title: String,
        detail: String?,
        badges: [String],
        selected: Bool
    ) -> some View {
        HStack(alignment: .center, spacing: MarinerSpacing.md) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(MarinerTypography.subheadlineSemibold)
                    .foregroundStyle(selected ? MarinerPalette.onPrimary : MarinerPalette.textFoam)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail {
                    Text(detail)
                        .font(MarinerTypography.caption)
                        .foregroundStyle(selected ? MarinerPalette.onPrimary.opacity(0.9) : MarinerPalette.textMuted)
                }
                if !badges.isEmpty {
                    HStack(spacing: MarinerSpacing.xs) {
                        ForEach(badges, id: \.self) { badge in
                            Text(badge)
                                .font(MarinerTypography.caption2)
                                .foregroundStyle(selected ? MarinerPalette.onPrimary : MarinerPalette.textMuted)
                                .padding(.horizontal, MarinerSpacing.xs)
                                .padding(.vertical, 2)
                                .background(
                                    Capsule().fill(
                                        selected
                                            ? MarinerPalette.onPrimary.opacity(0.16)
                                            : MarinerPalette.surfaceContainerHigh
                                    )
                                )
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if selected {
                Image(systemName: "checkmark")
                    .font(MarinerTypography.captionSemibold)
                    .foregroundStyle(MarinerPalette.onPrimary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, layout.density.cardPadding)
        .padding(.vertical, MarinerSpacing.xs)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(selected ? MarinerPalette.accent : MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(
                    selected ? MarinerPalette.accent : MarinerPalette.outlineVariant.opacity(0.7),
                    lineWidth: layout.focus.borderWidth
                )
        )
    }
}
