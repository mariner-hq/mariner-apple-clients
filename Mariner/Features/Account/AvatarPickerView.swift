import MarinerKit
import SwiftUI

/// Built-in avatar grid mirroring the web manifest plus an initials choice.
struct AvatarPickerView: View {
    @MarinerStrings private var strings
    let client: MarinerClient
    let currentKey: String?
    let displayName: String
    let onSelect: (String?) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(SessionStore.self) private var session
    @State private var account = AccountStore()

    private static let portraits = ["38", "39"]
    private static let crew: [String] = {
        var keys: [String] = []
        for n in 1...10 {
            keys.append("\(n)")
            keys.append("\(n)-1")
            keys.append("\(n)-2")
        }
        keys.append(contentsOf: ["11", "11-1", "12", "12-1", "12-2", "13", "13-1", "13-2", "14", "14-1", "14-2", "15", "15-1", "15-2", "16", "16-1", "17", "17-1", "18", "18-1", "19", "19-1", "20", "20-1", "21", "21-1", "22", "22-1", "23", "23-1", "24", "24-1", "25", "25-1", "26", "26-1", "27", "27-1", "28", "28-1", "29", "29-1", "30", "30-1", "31", "32", "33", "34", "35", "36", "37"])
        return keys
    }()
    private var keys: [String] { Self.portraits + Self.crew }
    private let columns = [GridItem(.adaptive(minimum: 64), spacing: 10)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(strings.account.avatarHint)
                        .font(.subheadline)
                        .foregroundStyle(MarinerPalette.textMuted)
                    if let errorMessage = account.profileError {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(MarinerPalette.error)
                    }
                    LazyVGrid(columns: columns, spacing: 10) {
                        Button {
                            select(nil)
                        } label: {
                            Text(initials)
                                .font(MarinerTypography.sectionTitle)
                                .foregroundStyle(MarinerPalette.onPrimary)
                                .frame(width: 64, height: 64)
                                .background(Circle().fill(MarinerPalette.accent))
                                .overlay(
                                    Circle().stroke(
                                        currentKey == nil ? MarinerPalette.accent : MarinerPalette.outlineVariant.opacity(0.5),
                                        lineWidth: currentKey == nil ? 3 : 1
                                    )
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(account.isSavingProfile)
                        .accessibilityLabel(strings.account.avatarInitials)
                        .accessibilityAddTraits(currentKey == nil ? .isSelected : [])

                        ForEach(keys, id: \.self) { key in
                            Button {
                                select(key)
                            } label: {
                                RemoteImage(path: "/avatars/\(key).webp", client: client)
                                    .frame(width: 64, height: 64)
                                    .clipShape(Circle())
                                    .overlay(
                                        Circle().stroke(
                                            currentKey == key ? MarinerPalette.accent : MarinerPalette.outlineVariant.opacity(0.5),
                                            lineWidth: currentKey == key ? 3 : 1
                                        )
                                    )
                            }
                            .buttonStyle(.plain)
                            .disabled(account.isSavingProfile)
                            .accessibilityLabel(strings.account.avatarTitle)
                            .accessibilityAddTraits(currentKey == key ? .isSelected : [])
                        }
                    }
                }
                .padding(MarinerSpacing.xl)
            }
            .scrollIndicators(.hidden)
            .marinerScreenBackground()
            .navigationTitle(strings.account.avatarTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(strings.common.close) { dismiss() }
                }
            }
        }
        .onChange(of: account.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
    }

    private var initials: String {
        let parts = displayName.split(whereSeparator: \.isWhitespace).prefix(2)
        let letters = parts.compactMap { $0.first.map { String($0).uppercased() } }.joined()
        return letters.isEmpty ? "?" : letters
    }

    private func select(_ key: String?) {
        Task {
            if let updated = await account.saveProfile(
                displayName: displayName,
                avatarKey: key,
                client: client
            ) {
                guard session.updateProfile(updated, for: client) else { return }
                onSelect(key)
                dismiss()
            }
        }
    }
}
