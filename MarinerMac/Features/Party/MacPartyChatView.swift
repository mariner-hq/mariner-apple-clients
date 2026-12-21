import MarinerKit
import SwiftUI

/// Room chat sheet: message ring, paced composer and the server's reaction
/// strip, shared with the live party model.
struct MacPartyChatView: View {
    @MarinerStrings private var strings
    let model: MacPartyLivePlayerModel
    let myUserId: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.marinerLayout) private var layout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var draft = ""

    private var reactions: [String] { PartyChatPolicy.reactionEmojis }
    private let columns = [GridItem(.adaptive(minimum: 44), spacing: MarinerSpacing.sm)]

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
                .overlay(MarinerPalette.outlineVariant.opacity(0.35))
            messageList
            Divider()
                .overlay(MarinerPalette.outlineVariant.opacity(0.35))
            reactionStrip
            if model.chatSendFailed {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(MarinerTypography.caption)
                        .accessibilityHidden(true)
                    Text(strings.party.chatSendFailed)
                        .font(MarinerTypography.caption)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(MarinerPalette.error)
                .padding(.horizontal, MarinerSpacing.md)
                .padding(.bottom, MarinerSpacing.xs)
                .accessibilityElement(children: .combine)
            }
            composer
        }
        .frame(minWidth: 440, minHeight: 520)
        .background(MarinerPalette.background)
        .onAppear {
            model.setChatOpen(true)
        }
        .onDisappear {
            model.setChatOpen(false)
        }
    }

    private var header: some View {
        HStack {
            Text(strings.party.chatTitle)
                .font(MarinerTypography.sectionTitle)
                .foregroundStyle(MarinerPalette.textFoam)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Button(strings.common.close) {
                dismiss()
            }
            .buttonStyle(MacLibrarySecondaryButtonStyle())
            .accessibilityLabel(strings.common.close)
        }
        .padding(.horizontal, MarinerSpacing.lg)
        .padding(.vertical, MarinerSpacing.md)
    }

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: MarinerSpacing.sm) {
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
            .scrollIndicators(.automatic)
            .onChange(of: model.detail?.recentChat.last?.id) { _, id in
                if let id {
                    withAnimation(
                        layout.motion.animation(.easeOut(duration: 0.2), reduceMotion: reduceMotion)
                    ) {
                        proxy.scrollTo(id, anchor: .bottom)
                    }
                }
            }
        }
    }

    private var reactionStrip: some View {
        LazyVGrid(columns: columns, spacing: MarinerSpacing.sm) {
            ForEach(reactions, id: \.self) { emoji in
                Button {
                    Task { await model.sendReaction(emoji) }
                } label: {
                    Text(emoji)
                        .font(MarinerTypography.sectionTitle)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(strings.partyChatReactWith(emoji))
            }
        }
        .padding(.horizontal, MarinerSpacing.md)
        .padding(.vertical, 6)
    }

    private var composer: some View {
        HStack(spacing: MarinerSpacing.sm) {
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
                .accessibilityLabel(strings.party.chatPlaceholder)
            Button {
                send()
            } label: {
                Group {
                    if model.isSendingChat {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityHidden(true)
                    } else {
                        Text(strings.party.send)
                    }
                }
                .frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(MacLibrarySecondaryButtonStyle())
            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel(strings.party.send)
        }
        .padding(MarinerSpacing.md)
    }

    private func messageRow(_ message: PartyChatMessage) -> some View {
        let mine = message.userId == myUserId
        let label = mine ? strings.party.you : message.displayName
        return HStack(alignment: .top, spacing: MarinerSpacing.sm) {
            MacPartyAvatarView(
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
                        .font(MarinerTypography.captionSemibold)
                        .foregroundStyle(mine ? MarinerPalette.textMuted : MarinerPalette.accent)
                    Text(message.body)
                        .font(MarinerTypography.subheadline)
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
