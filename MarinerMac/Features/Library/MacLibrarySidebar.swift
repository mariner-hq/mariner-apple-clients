import AppKit
import MarinerKit
import SwiftUI

/// Native-feeling macOS sidebar inside the split view column. It carries the
/// Port Light mark, the navigation-set destinations and a persistent account
/// footer that opens the account surface.
struct MacLibrarySidebar: View {
    @MarinerStrings private var strings
    let session: SessionStore.Session
    let selection: MacLibraryDestination
    let destinations: [MacLibraryDestination]
    let onSelect: (MacLibraryDestination) -> Void
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            brandHeader
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(destinations) { destination in
                        destinationRow(destination)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, MarinerSpacing.sm)
                .padding(.bottom, MarinerSpacing.lg)
            }
            .scrollIndicators(.hidden)
            Divider()
                .overlay(MarinerPalette.outlineVariant.opacity(0.35))
            accountFooter
                .padding(10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MarinerPalette.surfaceContainerLow)
    }

    private var brandHeader: some View {
        HStack(spacing: MarinerSpacing.sm) {
            Image("PortLight")
                .resizable()
                .scaledToFit()
                .frame(width: 30, height: 30)
                .accessibilityHidden(true)
            Text("Mariner")
                .font(MarinerTypography.sectionTitle)
                .foregroundStyle(MarinerPalette.textFoam)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, MarinerSpacing.lg)
        .padding(.top, MarinerSpacing.compact)
        .padding(.bottom, MarinerSpacing.ten)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func destinationRow(_ destination: MacLibraryDestination) -> some View {
        let selected = selection == destination
        let title = MacLibraryNavigationPolicy.title(destination, in: strings)
        return Button {
            onSelect(destination)
        } label: {
            HStack(spacing: MarinerSpacing.ten) {
                Image(systemName: MacLibraryNavigationPolicy.symbol(destination))
                    .font(MarinerTypography.iconBody)
                    .foregroundStyle(selected ? MarinerPalette.accent : MarinerPalette.textMuted)
                    .frame(width: 22)
                    .accessibilityHidden(true)
                Text(title)
                    .font(MarinerTypography.subheadlineSemibold)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark")
                        .font(MarinerTypography.captionSemibold)
                        .foregroundStyle(MarinerPalette.accent)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, MarinerSpacing.ten)
            .frame(
                maxWidth: .infinity,
                minHeight: max(44, layout.targets.minimumTargetHeight),
                alignment: .leading
            )
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .fill(selected ? MarinerPalette.surfaceContainerHigh : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .stroke(
                        selected
                            ? MarinerPalette.accent.opacity(layout.focus.ringOpacity)
                            : Color.clear,
                        lineWidth: layout.focus.borderWidth
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var accountFooter: some View {
        let selected = selection == .account
        let displayName = session.user.effectiveDisplayName
        return Button {
            onSelect(.account)
        } label: {
            HStack(spacing: MarinerSpacing.ten) {
                accountAvatar
                VStack(alignment: .leading, spacing: 2) {
                    Text(displayName)
                        .font(MarinerTypography.subheadlineSemibold)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("@\(session.user.username)")
                        .font(MarinerTypography.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward")
                    .font(MarinerTypography.captionSemibold)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .accessibilityHidden(true)
            }
            .padding(MarinerSpacing.sm)
            .frame(
                maxWidth: .infinity,
                minHeight: max(52, layout.targets.minimumTargetHeight),
                alignment: .leading
            )
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .fill(selected ? MarinerPalette.surfaceContainerHigh : MarinerPalette.surfaceContainer)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .stroke(
                        selected
                            ? MarinerPalette.accent.opacity(layout.focus.ringOpacity)
                            : MarinerPalette.outlineVariant.opacity(0.35),
                        lineWidth: selected ? layout.focus.ringWidth : layout.focus.borderWidth
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(strings.tabs.account), \(displayName)")
        .accessibilityValue("@\(session.user.username)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private var accountAvatar: some View {
        if let key = AvatarCatalog.normalizedKey(session.user.profile.avatarKey) {
            MacArtwork(client: session.client, path: "/avatars/\(key).webp")
                .frame(width: 36, height: 36)
                .clipShape(Circle())
                .overlay(
                    Circle().stroke(MarinerPalette.outlineVariant.opacity(0.4), lineWidth: 1)
                )
                .accessibilityHidden(true)
        } else {
            Text(MediaFormatting.initials(for: session.user.effectiveDisplayName))
                .font(MarinerTypography.footnoteSemibold)
                .foregroundStyle(MarinerPalette.onPrimary)
                .frame(width: 36, height: 36)
                .background(Circle().fill(MarinerPalette.accent))
                .accessibilityHidden(true)
        }
    }
}

/// Native-style split divider between the sidebar and the detail surface.
/// It stays in the same trailing position in both layout directions through
/// the owning `HStack`, drags relative to the physical pointer direction and
/// exposes an adjustable accessibility element for keyboard and VoiceOver.
struct MacLibrarySidebarDivider: View {
    @Binding var width: CGFloat
    let isSidebarVisible: Bool
    let onCollapse: () -> Void
    let onToggle: () -> Void
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.locale) private var locale
    @State private var dragStartWidth: CGFloat?

    private var copyLocale: AppLocale {
        LocaleResolver.matchLocale(locale.identifier) ?? .en
    }

    var body: some View {
        ZStack {
            Rectangle()
                .fill(MarinerPalette.outlineVariant.opacity(0.35))
                .frame(width: 1)
        }
        .frame(width: isSidebarVisible ? MacLibraryLayout.sidebarDividerWidth : 0)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(resizeGesture, including: isSidebarVisible ? .all : .none)
        .simultaneousGesture(
            TapGesture(count: 2).onEnded {
                guard isSidebarVisible else { return }
                onToggle()
            }
        )
        .modifier(MacResizeCursorModifier(isActive: isSidebarVisible))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(MacSidebarCopy.dividerLabel(for: copyLocale))
        .accessibilityValue(Text(verbatim: "\(Int(width.rounded()))"))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                width = MacLibraryLayout.adjustedSidebarWidth(
                    width,
                    delta: MacLibraryLayout.sidebarResizeStep
                )
            case .decrement:
                width = MacLibraryLayout.adjustedSidebarWidth(
                    width,
                    delta: -MacLibraryLayout.sidebarResizeStep
                )
            @unknown default:
                break
            }
        }
        .accessibilityHidden(!isSidebarVisible)
        .accessibilityIdentifier("macLibrarySidebarDivider")
    }

    private var resizeGesture: some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { value in
                guard isSidebarVisible else { return }
                let start = dragStartWidth ?? width
                if dragStartWidth == nil {
                    dragStartWidth = start
                }
                width = MacLibraryLayout.sidebarWidth(
                    startingAt: start,
                    dragTranslation: value.translation.width,
                    layoutDirection: layoutDirection
                )
            }
            .onEnded { value in
                guard let start = dragStartWidth else { return }
                dragStartWidth = nil
                if MacLibraryLayout.shouldCollapseSidebar(
                    startingAt: start,
                    dragTranslation: value.translation.width,
                    layoutDirection: layoutDirection
                ) {
                    onCollapse()
                } else {
                    width = MacLibraryLayout.sidebarWidth(
                        startingAt: start,
                        dragTranslation: value.translation.width,
                        layoutDirection: layoutDirection
                    )
                }
            }
    }
}

private struct MacResizeCursorModifier: ViewModifier {
    let isActive: Bool
    @State private var cursorPushed = false

    func body(content: Content) -> some View {
        content
            .onHover { hovering in
                updateCursor(hovering && isActive)
            }
            .onChange(of: isActive) { _, active in
                if !active {
                    updateCursor(false)
                }
            }
            .onDisappear {
                updateCursor(false)
            }
    }

    private func updateCursor(_ active: Bool) {
        if active && !cursorPushed {
            NSCursor.resizeLeftRight.push()
            cursorPushed = true
        } else if !active && cursorPushed {
            NSCursor.pop()
            cursorPushed = false
        }
    }
}
