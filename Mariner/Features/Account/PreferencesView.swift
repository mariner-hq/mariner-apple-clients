import MarinerKit
import SwiftUI

enum PreferencesPresentation: Equatable {
    case loading
    case failed(String)
    case empty
    case populated

    init(isLoading: Bool, hasPreferences: Bool, errorMessage: String?) {
        if hasPreferences {
            self = .populated
        } else if let errorMessage {
            self = .failed(errorMessage)
        } else if isLoading {
            self = .loading
        } else {
            self = .empty
        }
    }

    var isStandaloneState: Bool {
        if case .populated = self { return false }
        return true
    }
}

/// Profile preferences rendered from the server registry: section, label,
/// hint, control kind, options, bounds and source all come from
/// `/api/v1/me/preferences`.
struct PreferencesView: View {
    @MarinerStrings private var strings
    let client: MarinerClient
    @Environment(SessionStore.self) private var session
    @Environment(\.marinerLayout) private var layout
    @State private var store: PreferencesStore

    init(client: MarinerClient, language: LanguageStore) {
        self.client = client
        _store = State(initialValue: PreferencesStore(language: language))
    }

    private var presentation: PreferencesPresentation {
        PreferencesPresentation(
            isLoading: store.isLoading,
            hasPreferences: !store.visiblePreferences.isEmpty,
            errorMessage: store.errorMessage
        )
    }

    var body: some View {
        MarinerStateScrollView(isStandaloneState: presentation.isStandaloneState) {
            content
                .padding(.horizontal, layout.density.screenMargin)
                .padding(.top, MarinerSpacing.sm)
                .padding(.bottom, 32)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
        }
        .marinerScreenBackground()
        .marinerDetailChrome(title: strings.preferences.title)
        .task { await store.load(client: client) }
        .onChange(of: store.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch presentation {
        case .loading:
            LoadingStateView(label: strings.common.loading)
        case let .failed(error):
            MarinerMessageView(
                title: strings.preferences.couldNotLoad,
                message: error,
                actionTitle: strings.common.tryAgain,
                action: { Task { await store.load(client: client) } }
            )
        case .empty:
            MarinerMessageView(
                title: strings.preferences.emptyTitle,
                message: strings.preferences.emptyMessage
            )
        case .populated:
            VStack(alignment: .leading, spacing: 22) {
                if let error = store.errorMessage, !store.hasRowErrors {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(MarinerPalette.error)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(store.sections, id: \.self) { section in
                    let items = store.preferences(in: section)
                    if !items.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(strings.preferenceSectionTitle(section))
                                .font(MarinerTypography.sectionTitle)
                                .foregroundStyle(MarinerPalette.textFoam)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityAddTraits(.isHeader)
                            VStack(spacing: 0) {
                                ForEach(Array(items.enumerated()), id: \.element.id) { index, pref in
                                    if index > 0 {
                                        Divider().overlay(MarinerPalette.outlineVariant.opacity(0.35))
                                    }
                                    PreferenceRow(
                                        pref: pref,
                                        isSaving: store.savingKeys.contains(pref.key),
                                        isDisabled: store.isDisabled(pref),
                                        errorMessage: store.rowError(for: pref.key),
                                        onChange: { value in
                                            Task { await store.submit(pref, value: value, client: client) }
                                        },
                                        onReset: {
                                            Task { await store.reset(pref, client: client) }
                                        }
                                    )
                                    .padding(.horizontal, layout.density.cardPadding)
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
    let errorMessage: String?
    let onChange: (JSONValue) -> Void
    let onReset: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    private var label: String {
        strings.preferenceKeyLabel(pref.key)
    }

    private var controlsDisabled: Bool {
        isSaving || isDisabled
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            let header = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
            header {
                VStack(alignment: .leading, spacing: 3) {
                    Text(label)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MarinerPalette.textFoam)
                        .fixedSize(horizontal: false, vertical: true)
                    if let hint = strings.preferenceHint(pref.key) {
                        Text(hint)
                            .font(.caption)
                            .foregroundStyle(MarinerPalette.textMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text(strings.preferenceSourceLabel(pref.source))
                        .font(.caption2)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(MarinerPalette.error)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if !typeSize.isAccessibilitySize {
                    Spacer(minLength: 8)
                }
                resetButton
            }
            control
                .disabled(controlsDisabled)
                .opacity(controlsDisabled ? 0.6 : 1)
        }
        .padding(.vertical, 2)
    }

    private var resetButton: some View {
        Button(strings.preferences.reset, action: onReset)
            .font(.caption.weight(.semibold))
            .foregroundStyle(MarinerPalette.accent)
            .frame(minWidth: 44, minHeight: 44)
            .disabled(controlsDisabled)
            .opacity(controlsDisabled ? 0.5 : 1)
            .accessibilityLabel(String(format: strings.preferences.resetNamedFormat, label))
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
            .frame(minHeight: 44)
            .accessibilityLabel(label)

        case "percent":
            PreferenceSlider(
                label: label,
                value: pref.intValue ?? 0,
                bounds: 0...100,
                valueText: { String(format: strings.preferences.percentFormat, $0) },
                onCommit: { onChange(.number(Double($0))) }
            )

        case "int":
            let lower = pref.min ?? 0
            let upper = max(pref.max ?? 100, lower)
            PreferenceSlider(
                label: label,
                value: pref.intValue ?? lower,
                bounds: lower...upper,
                valueText: { String(format: strings.preferences.secondsFormat, $0) },
                onCommit: { onChange(.number(Double($0))) }
            )

        case "language":
            Menu {
                if pref.key == "interface.language" {
                    Button(strings.preferences.matchDevice) { onChange(.string("")) }
                    ForEach(AppLocale.allCases, id: \.self) { locale in
                        Button(locale.nativeName) { onChange(.string(locale.rawValue)) }
                    }
                } else {
                    Button(strings.preferenceLanguageLabel("")) { onChange(.string("")) }
                    ForEach(AppStrings.preferenceLanguageCodes, id: \.self) { code in
                        Button(strings.preferenceLanguageLabel(code)) { onChange(.string(code)) }
                    }
                }
            } label: {
                HStack {
                    Text(languageLabel)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(MarinerPalette.accent)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 44)
            }
            .accessibilityLabel(label)
            .accessibilityValue(languageLabel)

        case "oneof":
            let options = effectiveOptions
            if options.isEmpty {
                readOnlyValue
            } else {
                Menu {
                    ForEach(options, id: \.self) { option in
                        Button(strings.preferenceOptionLabel(key: pref.key, option: option)) {
                            onChange(.string(option))
                        }
                    }
                } label: {
                    HStack {
                        Text(strings.preferenceOptionLabel(
                            key: pref.key,
                            option: pref.stringValue ?? options.first ?? ""
                        ))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(MarinerPalette.accent)
                        .multilineTextAlignment(.leading)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption)
                            .foregroundStyle(MarinerPalette.textMuted)
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                }
                .accessibilityLabel(label)
                .accessibilityValue(strings.preferenceOptionLabel(
                    key: pref.key,
                    option: pref.stringValue ?? options.first ?? ""
                ))
            }

        default:
            readOnlyValue
        }
    }

    private var effectiveOptions: [String] {
        if !pref.options.isEmpty { return pref.options }
        if let value = pref.stringValue, !value.isEmpty { return [value] }
        return []
    }

    private var readOnlyValue: some View {
        Text(pref.stringValue ?? "")
            .font(.caption)
            .foregroundStyle(MarinerPalette.textMuted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var languageLabel: String {
        let raw = pref.stringValue ?? ""
        if pref.key == "interface.language" {
            guard !raw.isEmpty, let locale = AppLocale(rawValue: raw) else {
                return strings.preferences.matchDevice
            }
            return locale.nativeName
        }
        return strings.preferenceLanguageLabel(raw)
    }
}

/// Slider that tracks the finger with a local draft and writes only the final
/// value when editing ends, so in-flight saves never pin the thumb to the
/// first intermediate value. Adjustments that arrive without an editing-end
/// callback, such as VoiceOver increments, commit immediately through the
/// coalescing store path. Server refreshes and failed-write rollbacks
/// resynchronize the draft whenever the viewer is not dragging.
private struct PreferenceSlider: View {
    let label: String
    let value: Int
    let bounds: ClosedRange<Int>
    let valueText: (Int) -> String
    let onCommit: (Int) -> Void
    @State private var draft: PreferenceSliderDraft
    @State private var isEditing = false

    init(
        label: String,
        value: Int,
        bounds: ClosedRange<Int>,
        valueText: @escaping (Int) -> String,
        onCommit: @escaping (Int) -> Void
    ) {
        self.label = label
        self.value = value
        self.bounds = bounds
        self.valueText = valueText
        self.onCommit = onCommit
        _draft = State(initialValue: PreferenceSliderDraft(initialValue: value, bounds: bounds))
    }

    var body: some View {
        let current = draft.value
        VStack(alignment: .leading, spacing: 4) {
            Slider(
                value: Binding(
                    get: { Double(draft.value) },
                    set: { newValue in
                        if isEditing {
                            draft.drag(to: newValue)
                        } else if let committed = draft.commit(newValue) {
                            onCommit(committed)
                        }
                    }
                ),
                in: Double(bounds.lowerBound)...Double(bounds.upperBound),
                step: 1
            ) { editing in
                isEditing = editing
                guard !editing, let committed = draft.commit(Double(draft.value)) else { return }
                onCommit(committed)
            }
            .tint(MarinerPalette.accent)
            .accessibilityLabel(label)
            .accessibilityValue(valueText(current))
            Text(valueText(current))
                .font(.caption)
                .foregroundStyle(MarinerPalette.textMuted)
                .monospacedDigit()
        }
        .onChange(of: value) { _, newValue in
            guard !isEditing else { return }
            draft.synchronize(with: newValue)
        }
    }
}
