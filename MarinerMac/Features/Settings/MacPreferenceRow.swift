import MarinerKit
import SwiftUI

/// One registry-driven preference row: localized label, hint, source,
/// optimistic/rollback error, reset action and kind-specific control.
struct MacPreferenceRow: View {
    @MarinerStrings private var strings
    let pref: PreferenceValue
    let isSaving: Bool
    let isDisabled: Bool
    let errorMessage: String?
    let onChange: (JSONValue) -> Void
    let onReset: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.marinerLayout) private var layout

    private var label: String {
        strings.preferenceKeyLabel(pref.key)
    }

    private var controlsDisabled: Bool {
        isSaving || isDisabled
    }

    var body: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            let headerLayout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: MarinerSpacing.sm))
                : AnyLayout(HStackLayout(alignment: .top, spacing: MarinerSpacing.sm))
            headerLayout {
                VStack(alignment: .leading, spacing: 3) {
                    Text(label)
                        .font(MarinerTypography.subheadlineSemibold)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .fixedSize(horizontal: false, vertical: true)
                    if let hint = strings.preferenceHint(pref.key) {
                        Text(hint)
                            .font(MarinerTypography.caption)
                            .foregroundStyle(MarinerPalette.textMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text(strings.preferenceSourceLabel(pref.source))
                        .font(MarinerTypography.caption2)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    if let errorMessage {
                        Text(errorMessage)
                            .font(MarinerTypography.caption)
                            .foregroundStyle(MarinerPalette.error)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if !typeSize.isAccessibilitySize {
                    Spacer(minLength: MarinerSpacing.sm)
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
            .font(MarinerTypography.captionSemibold)
            .foregroundStyle(MarinerPalette.accent)
            .frame(minWidth: 44, minHeight: 44)
            .buttonStyle(.plain)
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
            .toggleStyle(.switch)
            .tint(MarinerPalette.accent)
            .frame(minHeight: 44)
            .accessibilityLabel(label)

        case "percent":
            MacPreferenceSlider(
                label: label,
                value: pref.intValue ?? 0,
                bounds: 0...100,
                valueText: { String(format: strings.preferences.percentFormat, $0) },
                onCommit: { onChange(.number(Double($0))) }
            )

        case "int":
            let lower = pref.min ?? 0
            let upper = max(pref.max ?? 100, lower)
            MacPreferenceSlider(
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
                        .font(MarinerTypography.subheadlineSemibold)
                        .foregroundStyle(MarinerPalette.accent)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: MarinerSpacing.sm)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(MarinerTypography.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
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
                        .font(MarinerTypography.subheadlineSemibold)
                        .foregroundStyle(MarinerPalette.accent)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: MarinerSpacing.sm)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(MarinerTypography.caption)
                            .foregroundStyle(MarinerPalette.textMuted)
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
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
            .font(MarinerTypography.caption)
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

/// Slider that keeps a local drag draft and commits once when editing ends.
/// Accessibility and keyboard adjustments without an editing-end callback
/// commit immediately through the same coalescing store path. Server updates
/// and failed-write rollbacks resynchronize the draft while not dragging.
private struct MacPreferenceSlider: View {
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
        VStack(alignment: .leading, spacing: MarinerSpacing.xs) {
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
                .font(MarinerTypography.caption)
                .foregroundStyle(MarinerPalette.textMuted)
                .monospacedDigit()
        }
        .onChange(of: value) { _, newValue in
            guard !isEditing else { return }
            draft.synchronize(with: newValue)
        }
    }
}
