import SwiftUI

public extension EnvironmentValues {
    /// Active theme snapshot injected at the app root. Components that need
    /// capabilities or tokens read this environment instead of process-wide
    /// `ThemeRuntime` state.
    @Entry var marinerTheme: ThemeSnapshot = .marinerDark

    /// Semantic layout roles resolved from the active snapshot.
    @Entry var marinerLayout: MarinerThemeLayout = .marinerDark

    /// Whether rating metadata should render for the signed-in profile and
    /// active theme capability. Defaults to visible for standalone previews.
    @Entry var marinerShowsRatingText: Bool = true
}

public extension View {
    /// Installs the active theme snapshot, resolved layout roles and rating
    /// capability into the SwiftUI environment.
    func marinerThemeContext(
        _ snapshot: ThemeSnapshot,
        showsRatingText: Bool? = nil
    ) -> some View {
        self
            .environment(\.marinerTheme, snapshot)
            .environment(\.marinerLayout, MarinerThemeLayout(themeLayout: snapshot.layout))
            .environment(
                \.marinerShowsRatingText,
                showsRatingText ?? snapshot.capabilities.showRatingText
            )
    }
}
