import MarinerKit
import SwiftUI

/// Presentation states for the shared registry-driven preferences surface.
enum MacPreferencesPresentation: Equatable {
    case signedOut(String)
    case loading
    case failed(String)
    case empty
    case populated

    init(
        isSignedIn: Bool,
        signedOutMessage: String,
        hasRequestedLoad: Bool,
        isLoading: Bool,
        hasPreferences: Bool,
        errorMessage: String?
    ) {
        if !isSignedIn {
            self = .signedOut(signedOutMessage)
        } else if !hasRequestedLoad {
            self = .loading
        } else if hasPreferences {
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

/// Shared macOS preferences surface used by the native Settings scene and the
/// Account preferences sheet. Sections, order, controls and bounds come from
/// the server preference registry; writes use the shared `PreferencesStore`
/// with optimistic overlays, rollback, dependency disabling and coalescing.
struct MacPreferencesView: View {
    var onClose: (() -> Void)?
    @MarinerStrings private var strings
    @Environment(SessionStore.self) private var sessionStore
    @Environment(MacSettingsModel.self) private var settings
    @Environment(\.marinerLayout) private var layout

    private var presentation: MacPreferencesPresentation {
        let store = settings.store
        return MacPreferencesPresentation(
            isSignedIn: sessionStore.currentSession != nil,
            signedOutMessage: sessionStore.notice ?? strings.login.enterCredentials,
            hasRequestedLoad: settings.hasRequestedLoad,
            isLoading: store?.isLoading ?? false,
            hasPreferences: !(store?.visiblePreferences.isEmpty ?? true),
            errorMessage: store?.errorMessage
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: layout.density.detailSpacing) {
                header
                content
            }
            .padding(.horizontal, max(MarinerSpacing.xxl, layout.density.screenMargin + MarinerSpacing.sm))
            .padding(.vertical, MarinerSpacing.xxl)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .background(MarinerPalette.background)
        .task(id: sessionStore.currentSession?.id) {
            guard let active = sessionStore.currentSession else {
                settings.clear()
                return
            }
            settings.bind(to: active)
            await settings.loadIfNeeded(sessionStore: sessionStore, client: active.client)
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: MarinerSpacing.md) {
            Text(strings.preferences.title)
                .font(MarinerTypography.screenTitle)
                .foregroundStyle(MarinerPalette.textFoam)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if let onClose {
                Button(strings.common.close, action: onClose)
                    .buttonStyle(MacAccountSecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel(strings.common.close)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch presentation {
        case let .signedOut(message):
            signedOutState(message)
        case .loading:
            MacLibraryLoadingView(label: strings.common.loading)
        case let .failed(error):
            MacLibraryMessageView(
                title: strings.preferences.couldNotLoad,
                message: error,
                actionTitle: strings.common.tryAgain,
                action: reload
            )
        case .empty:
            MacLibraryMessageView(
                title: strings.preferences.emptyTitle,
                message: strings.preferences.emptyMessage
            )
        case .populated:
            if let store = settings.store {
                populatedContent(store)
            } else {
                MacLibraryLoadingView(label: strings.common.loading)
            }
        }
    }

    private func signedOutState(_ message: String) -> some View {
        VStack(spacing: layout.density.rowSpacing + 4) {
            Image("PortLight")
                .resizable()
                .scaledToFit()
                .frame(width: 64, height: 64)
                .accessibilityHidden(true)
            Text(message)
                .font(MarinerTypography.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 48)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func populatedContent(_ store: PreferencesStore) -> some View {
        VStack(alignment: .leading, spacing: layout.density.detailSpacing) {
            if let error = store.errorMessage, !store.hasRowErrors {
                Text(error)
                    .font(MarinerTypography.footnote)
                    .foregroundStyle(MarinerPalette.error)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(store.sections, id: \.self) { section in
                let items = store.preferences(in: section)
                if !items.isEmpty {
                    VStack(alignment: .leading, spacing: layout.density.textSpacing + 4) {
                        Text(strings.preferenceSectionTitle(section))
                            .font(MarinerTypography.sectionTitle)
                            .foregroundStyle(MarinerPalette.textFoam)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                        MacAccountChoiceGroup {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, pref in
                                if index > 0 {
                                    MacAccountDivider()
                                }
                                MacPreferenceRow(
                                    pref: pref,
                                    isSaving: store.savingKeys.contains(pref.key),
                                    isDisabled: store.isDisabled(pref),
                                    errorMessage: store.rowError(for: pref.key),
                                    onChange: { value in
                                        submit(pref, value: value)
                                    },
                                    onReset: {
                                        reset(pref)
                                    }
                                )
                                .padding(.horizontal, layout.density.cardPadding)
                                .padding(.vertical, MarinerSpacing.ten)
                            }
                        }
                    }
                }
            }
        }
    }

    private func submit(_ pref: PreferenceValue, value: JSONValue) {
        guard let active = sessionStore.currentSession else { return }
        let client = active.client
        Task {
            _ = await settings.submit(
                pref,
                value: value,
                sessionStore: sessionStore,
                client: client
            )
        }
    }

    private func reset(_ pref: PreferenceValue) {
        guard let active = sessionStore.currentSession else { return }
        let client = active.client
        Task {
            _ = await settings.reset(pref, sessionStore: sessionStore, client: client)
        }
    }

    private func reload() {
        guard let active = sessionStore.currentSession else { return }
        let client = active.client
        Task {
            await settings.reload(sessionStore: sessionStore, client: client)
        }
    }
}
