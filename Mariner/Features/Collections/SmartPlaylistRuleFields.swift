import MarinerKit
import SwiftUI

/// Numeric rule input that keeps the viewer's literal text locally while it is
/// being typed (so partial decimals and clearing are never lost to a
/// reformatted parent value), and reports each change so incomplete values can
/// be dropped from the compiled rule tree until they become valid.
struct RuleNumericField: View {
    let initial: String
    let placeholder: String
    let decimal: Bool
    let accessibilityLabel: String
    let onChange: (String) -> Void
    @State private var text: String

    init(
        initial: String,
        placeholder: String,
        decimal: Bool,
        accessibilityLabel: String,
        onChange: @escaping (String) -> Void
    ) {
        self.initial = initial
        self.placeholder = placeholder
        self.decimal = decimal
        self.accessibilityLabel = accessibilityLabel
        self.onChange = onChange
        _text = State(initialValue: initial)
    }

    var body: some View {
        TextField(
            placeholder,
            text: Binding(
                get: { text },
                set: { newValue in
                    text = newValue
                    onChange(newValue)
                }
            )
        )
        .textFieldStyle(.plain)
        .keyboardType(decimal ? .decimalPad : .numberPad)
        .autocorrectionDisabled()
        .padding(.horizontal, MarinerSpacing.md)
        .frame(minHeight: 44)
        .foregroundStyle(MarinerPalette.textFoam)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                .fill(MarinerPalette.surfaceContainerHigh)
        )
        .accessibilityLabel(accessibilityLabel)
    }
}
