import MarinerKit
import SwiftUI

/// Profile preferences rendered from the server registry: section, label,
/// control kind and bounds all come from `/api/v1/me/preferences`.
struct PreferencesView: View {
    @MarinerStrings private var strings
    let client: MarinerClient
    @Environment(SessionStore.self) private var session
    @State private var store = PreferencesStore()

    private let sections = ["interface", "playback", "subtitles", "accessibility", "discovery"]

    var body: some View {
        ScrollView {
            content
                .padding(.horizontal, MarinerSpacing.xl)
                .padding(.top, MarinerSpacing.sm)
                .padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .marinerScreenBackground()
        .marinerDetailChrome(title: strings.preferences.title)
        .task { await store.load(client: client) }
        .onChange(of: store.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
    }

    @ViewBuilder
    private var content: some View {
        if store.isLoading && store.preferences.isEmpty {
            LoadingStateView(label: strings.common.loading)
        } else if let error = store.errorMessage, store.preferences.isEmpty {
            MarinerMessageView(
                title: strings.preferences.couldNotLoad,
                message: error,
                actionTitle: strings.common.tryAgain,
                action: { Task { await store.load(client: client) } }
            )
        } else {
            VStack(alignment: .leading, spacing: 22) {
                if let error = store.errorMessage {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(MarinerPalette.error)
                }
                let autoplayOff = store.preferences.first(where: { $0.key == "playback.autoplay_next" })?.boolValue == false
                ForEach(sections, id: \.self) { section in
                    let items = store.preferences(in: section)
                    if !items.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(strings.preferenceSectionTitle(section))
                                .font(MarinerTypography.sectionTitle)
                                .foregroundStyle(MarinerPalette.textFoam)
                            VStack(spacing: 0) {
                                ForEach(Array(items.enumerated()), id: \.element.id) { index, pref in
                                    if index > 0 {
                                        Divider().overlay(MarinerPalette.outlineVariant.opacity(0.35))
                                    }
                                    PreferenceRow(
                                        pref: pref,
                                        isSaving: store.savingKeys.contains(pref.key),
                                        isDisabled: autoplayOff && pref.key == "playback.next_up_wait",
                                        onChange: { value in
                                            Task { await store.set(pref, value: value, client: client) }
                                        },
                                        onReset: {
                                            Task { await store.reset(pref, client: client) }
                                        }
                                    )
                                    .padding(.horizontal, MarinerSpacing.compact)
                                    .padding(.vertical, MarinerSpacing.ten)
                                }
                            }
                            .background(
                                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                                    .fill(MarinerPalette.surfaceContainer)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                                    .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
                            )
                        }
                    }
                }
            }
        }
    }
}

private struct PreferenceRow: View {
    @MarinerStrings private var strings
    let pref: PreferenceValue
    let isSaving: Bool
    let isDisabled: Bool
    let onChange: (JSONValue) -> Void
    let onReset: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(strings.preferenceKeyLabel(pref.key))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MarinerPalette.textFoam)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if pref.source == "profile" {
                    Button(strings.preferences.reset, action: onReset)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(MarinerPalette.accent)
                        .frame(minHeight: 44)
                        .disabled(isSaving)
                        .accessibilityLabel(strings.preferences.reset)
                }
            }
            control
                .disabled(isSaving || isDisabled)
                .opacity(isSaving || isDisabled ? 0.6 : 1)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var control: some View {
        switch pref.kind {
        case "bool":
            Toggle(isOn: Binding(
                get: { pref.boolValue ?? false },
                set: { onChange(.bool($0)) }
            )) {
                EmptyView()
            }
            .labelsHidden()
            .tint(MarinerPalette.accent)
            .accessibilityLabel(strings.preferenceKeyLabel(pref.key))

        case "percent":
            VStack(alignment: .leading, spacing: 4) {
                Slider(
                    value: Binding(
                        get: { Double(pref.intValue ?? 0) },
                        set: { onChange(.number($0.rounded())) }
                    ),
                    in: 0...100,
                    step: 1
                )
                .tint(MarinerPalette.accent)
                Text(String(format: strings.preferences.percentFormat, pref.intValue ?? 0))
                    .font(.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .monospacedDigit()
            }

        case "int":
            VStack(alignment: .leading, spacing: 4) {
                Slider(
                    value: Binding(
                        get: { Double(pref.intValue ?? pref.min ?? 0) },
                        set: { onChange(.number($0.rounded())) }
                    ),
                    in: Double(pref.min ?? 0)...Double(max(pref.max ?? 30, pref.min ?? 0)),
                    step: 1
                )
                .tint(MarinerPalette.accent)
                Text(String(format: strings.preferences.secondsFormat, pref.intValue ?? 0))
                    .font(.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .monospacedDigit()
            }

        case "language":
            Menu {
                Button(strings.preferences.matchDevice) { onChange(.string("")) }
                ForEach(AppLocale.allCases, id: \.self) { locale in
                    Button(locale.nativeName) { onChange(.string(locale.rawValue)) }
                }
            } label: {
                HStack {
                    Text(languageLabel)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(MarinerPalette.accent)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                }
                .frame(minHeight: 44)
            }

        case "oneof":
            Menu {
                ForEach(pref.options, id: \.self) { option in
                    Button(strings.preferenceOptionLabel(key: pref.key, option: option)) {
                        onChange(.string(option))
                    }
                }
            } label: {
                HStack {
                    Text(strings.preferenceOptionLabel(
                        key: pref.key,
                        option: pref.stringValue ?? pref.options.first ?? ""
                    ))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(MarinerPalette.accent)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                }
                .frame(minHeight: 44)
            }

        default:
            Text(pref.stringValue ?? "")
                .font(.caption)
                .foregroundStyle(MarinerPalette.textMuted)
        }
    }

    private var languageLabel: String {
        guard let raw = pref.stringValue, !raw.isEmpty, let locale = AppLocale(rawValue: raw) else {
            return strings.preferences.matchDevice
        }
        return locale.nativeName
    }
}
