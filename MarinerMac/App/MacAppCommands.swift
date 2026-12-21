import AppKit
import MarinerKit
import SwiftUI

/// Pure enablement rules for the native Mac menu commands. Commands belong to
/// the signed-in library window and are unavailable while signed out, during
/// an open player or while any sheet is attached.
struct MacCommandAvailability: Equatable, Sendable {
    let isSignedIn: Bool
    let isPlayerPresented: Bool
    let hasActiveSheet: Bool

    var allowsLibraryCommands: Bool {
        isSignedIn && !isPlayerPresented && !hasActiveSheet
    }
}

/// Live AppKit sheet probe used alongside SwiftUI sheet notifications so a
/// shortcut cannot slip through before the presentation state settles.
@MainActor
enum MacWindowSheetProbe {
    static var hasAttachedSheet: Bool {
        let application = NSApplication.shared
        if application.modalWindow != nil { return true }
        return application.windows.contains { window in
            window.attachedSheet != nil || window.isSheet
        }
    }
}

/// Focused-scene actions offered by the signed-in library shell. Menu
/// commands call the same navigation, search, refresh and tour entry points as
/// the shell chrome instead of installing a second keyboard handler.
@MainActor
struct MacLibraryCommandActions {
    let availableDestinations: Set<MacLibraryDestination>
    let isSidebarVisible: Bool
    let selectDestination: (MacLibraryDestination) -> Void
    let openSearch: () -> Void
    let refresh: () -> Void
    let openTour: () -> Void
    let toggleSidebar: () -> Void

    func canNavigate(to destination: MacLibraryDestination) -> Bool {
        availableDestinations.contains(destination)
    }
}

private struct MacLibraryCommandActionsKey: FocusedValueKey {
    typealias Value = MacLibraryCommandActions
}

extension FocusedValues {
    var macLibraryCommands: MacLibraryCommandActions? {
        get { self[MacLibraryCommandActionsKey.self] }
        set { self[MacLibraryCommandActionsKey.self] = newValue }
    }
}

extension EnvironmentValues {
    /// Set by `MacRootView` while the integrated player covers the shell so
    /// library command shortcuts and menu items stay disabled.
    @Entry var macPlayerPresented = false
}

/// Native menu commands shared by the library window: View navigation,
/// Easy Reading, Search and Refresh, plus Help tour replay. Every item is
/// driven by the focused library scene value, so it is disabled when signed
/// out, while the Settings window is key, during playback or behind a sheet.
struct MacAppCommands: Commands {
    let strings: AppStrings
    let easyReading: Binding<Bool>
    @FocusedValue(\.macLibraryCommands) private var commands

    var body: some Commands {
        CommandGroup(replacing: .sidebar) {
            Button(sidebarToggleTitle) {
                commands?.toggleSidebar()
            }
            .keyboardShortcut("s", modifiers: [.command, .control])
            .disabled(commands == nil)
        }

        CommandGroup(after: .sidebar) {
            Button(strings.tabs.home) {
                commands?.selectDestination(.home)
            }
            .keyboardShortcut("1", modifiers: .command)
            .disabled(commands?.canNavigate(to: .home) != true)

            Button(strings.libraries.title) {
                commands?.selectDestination(.libraries)
            }
            .keyboardShortcut("2", modifiers: .command)
            .disabled(commands?.canNavigate(to: .libraries) != true)

            Button(strings.favorites.title) {
                commands?.selectDestination(.favorites)
            }
            .keyboardShortcut("3", modifiers: .command)
            .disabled(commands?.canNavigate(to: .favorites) != true)

            Divider()

            Toggle(strings.meta.easyReading, isOn: gatedEasyReadingBinding)
                .disabled(commands == nil)

            Divider()

            Button(strings.more.search) {
                commands?.openSearch()
            }
            .keyboardShortcut("k", modifiers: .command)
            .disabled(commands == nil)

            Button(strings.common.tryAgain) {
                commands?.refresh()
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(commands == nil)
        }

        CommandGroup(replacing: .help) {
            Button(strings.tour.title) {
                commands?.openTour()
            }
            .disabled(commands == nil)
        }
    }

    private var sidebarToggleTitle: String {
        let isVisible = commands?.isSidebarVisible ?? true
        return isVisible ? strings.tabs.hideSidebar : strings.tabs.showSidebar
    }

    private var gatedEasyReadingBinding: Binding<Bool> {
        let allowsChanges = commands != nil
        return Binding(
            get: { easyReading.wrappedValue },
            set: { newValue in
                guard allowsChanges else { return }
                easyReading.wrappedValue = newValue
            }
        )
    }
}
