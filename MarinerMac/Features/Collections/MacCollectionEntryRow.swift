import MarinerKit
import SwiftUI

/// Poster-shaped row used by collection and smart playlist detail lists.
/// The leading button opens the media target through the shell; an optional
/// trailing control stays separate so actions never nest inside the link.
struct MacCollectionEntryRow<Trailing: View>: View {
    let data: MacLibraryPosterData
    let client: MarinerClient
    let onOpen: () -> Void
    @ViewBuilder let trailing: () -> Trailing
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        HStack(spacing: MarinerSpacing.sm) {
            Button(action: onOpen) {
                rowContent
            }
            .buttonStyle(MacHomePressButtonStyle())
            .accessibilityLabel(data.accessibilityLabel)
            trailing()
        }
        .padding(layout.density.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(
                    MarinerPalette.outlineVariant.opacity(
                        layout.chrome.usesSolidChrome ? 0.65 : 0.35
                    ),
                    lineWidth: layout.focus.borderWidth
                )
        )
    }

    private var rowContent: some View {
        HStack(spacing: MarinerSpacing.md) {
            Rectangle()
                .fill(MarinerPalette.surfaceContainerHigh)
                .frame(width: 56, height: 84)
                .overlay {
                    MacArtwork(client: client, path: data.artPath)
                }
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: MarinerRadius.tiny, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: MarinerRadius.tiny, style: .continuous)
                        .stroke(
                            MarinerPalette.outlineVariant.opacity(0.35),
                            lineWidth: layout.focus.borderWidth
                        )
                )
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(data.title)
                    .font(MarinerTypography.subheadlineSemibold)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle = data.subtitle?.trimmedNonEmpty {
                    Text(subtitle)
                        .font(MarinerTypography.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

extension MacCollectionEntryRow where Trailing == EmptyView {
    init(
        data: MacLibraryPosterData,
        client: MarinerClient,
        onOpen: @escaping () -> Void
    ) {
        self.data = data
        self.client = client
        self.onOpen = onOpen
        self.trailing = { EmptyView() }
    }
}
