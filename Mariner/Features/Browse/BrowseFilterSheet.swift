import MarinerKit
import SwiftUI

/// Adaptive native filter editor for browse scopes and smart playlists. The
/// draft owns all selection, validation and encoding rules in MarinerKit so
/// every platform produces deterministic request trees.
struct BrowseFilterSheet: View {
    @MarinerStrings private var strings
    let section: LibrarySection?
    let client: MarinerClient?
    let onApply: (BrowseFilter) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(SessionStore.self) private var session: SessionStore?
    @Environment(HomeStore.self) private var home: HomeStore?
    @State private var draft: BrowseFilterDraft
    @State private var genres = GenresStore()
    @State private var peopleSearch = PeopleSearchStore()
    @State private var nameLookup = SmartPlaylistLookupStore()
    @State private var personQuery = ""
    @State private var personNames: [String: String] = [:]

    private static let libraryKinds = ["movie", "tv", "music"]
    private static let addedOptions = [7, 30, 90]
    private static let contentRatings = [
        "G", "PG", "PG-13", "R", "NC-17",
        "TV-Y", "TV-Y7", "TV-G", "TV-PG", "TV-14", "TV-MA",
    ]
    private static let providerOptions = ["tmdb", "tvdb"]

    init(
        filter: BrowseFilter,
        section: LibrarySection? = nil,
        client: MarinerClient? = nil,
        onApply: @escaping (BrowseFilter) -> Void
    ) {
        self.section = section
        self.client = client
        self.onApply = onApply
        var initial = BrowseFilterDraft(filter: filter)
        if section != nil { initial.kinds = [] }
        _draft = State(initialValue: initial)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    sectionGrid
                    validationMessage
                    actions
                }
                .padding(.horizontal, layout.density.screenMargin)
                .padding(.vertical, MarinerSpacing.md)
                .marinerContentWidth()
            }
            .scrollIndicators(.hidden)
            .marinerScreenBackground()
            .navigationTitle(strings.browse.filters)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(strings.common.close) { dismiss() }
                }
            }
        }
        .task {
            guard let client else { return }
            await genres.load(client: client)
        }
        .task(id: draft.people) {
            guard let client, !draft.people.isEmpty else { return }
            await nameLookup.loadPersonNames(ids: draft.people, client: client)
        }
        .task(id: personQuery) {
            guard let client else { return }
            let trimmed = personQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.count >= 2 {
                do {
                    try await Task.sleep(for: .milliseconds(250))
                } catch {
                    return
                }
            } else {
                peopleSearch.clear()
                return
            }
            await peopleSearch.search(query: trimmed, client: client)
        }
        .onChange(of: genres.authExpired) { _, expired in
            if expired, let client { session?.handleUnauthorized(for: client) }
        }
        .onChange(of: peopleSearch.authExpired) { _, expired in
            if expired, let client { session?.handleUnauthorized(for: client) }
        }
        .onChange(of: nameLookup.authExpired) { _, expired in
            if expired, let client { session?.handleUnauthorized(for: client) }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(strings.appliedFilterCount(draft.appliedCount))
                .font(.footnote.weight(.semibold))
                .foregroundStyle(draft.appliedCount > 0 ? MarinerPalette.accent : MarinerPalette.textMuted)
            Text(strings.browse.matchConjunction)
                .font(.caption.weight(.semibold))
                .foregroundStyle(MarinerPalette.textMuted)
            chipFlow {
                choiceChip(
                    strings.browse.matchAll,
                    selected: draft.conjunction == .and
                ) {
                    draft.conjunction = .and
                }
                choiceChip(
                    strings.browse.matchAny,
                    selected: draft.conjunction == .or
                ) {
                    draft.conjunction = .or
                }
            }
        }
    }

    private var sectionGrid: some View {
        let columns = typeSize.isAccessibilitySize
            ? [GridItem(.flexible(), spacing: 16, alignment: .top)]
            : [GridItem(.adaptive(minimum: 290), spacing: 16, alignment: .top)]
        return LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
            if section == nil {
                typeSection
            }
            watchedSection
            addedSection
            metadataSection
            titleSection
            genreSection
            yearSection
            ratingSection
            marinerScoreSection
            contentRatingSection
            librarySection
            personSection
            providerScoreSection
            moreSection
        }
    }

    @ViewBuilder
    private var typeSection: some View {
        section(title: strings.browse.kind) {
            chipFlow {
                choiceChip(strings.browse.all, selected: draft.kinds.isEmpty) {
                    draft.kinds = []
                }
                ForEach(Self.libraryKinds, id: \.self) { kind in
                    choiceChip(kindLabel(kind), selected: draft.kinds.contains(kind)) {
                        draft.toggleKind(kind)
                    }
                }
            }
        }
    }

    private func kindLabel(_ raw: String) -> String {
        switch raw {
        case "movie": strings.libraryTypes.movie
        case "tv": strings.libraryTypes.tv
        case "music": strings.libraryTypes.music
        case "other": strings.libraryTypes.other
        default: raw.capitalized
        }
    }

    @ViewBuilder
    private var watchedSection: some View {
        section(title: strings.browse.watched) {
            chipFlow {
                choiceChip(strings.browse.all, selected: draft.watched == nil) {
                    draft.watched = nil
                }
                choiceChip(strings.browse.watched, selected: draft.watched == true) {
                    draft.watched = true
                }
                choiceChip(strings.browse.unwatched, selected: draft.watched == false) {
                    draft.watched = false
                }
            }
        }
    }

    @ViewBuilder
    private var addedSection: some View {
        let options = addedDayOptions
        section(title: strings.browse.addedWithin) {
            chipFlow {
                choiceChip(strings.browse.all, selected: draft.addedWithinDays == nil) {
                    draft.addedWithinDays = nil
                }
                ForEach(options, id: \.self) { days in
                    choiceChip(
                        String(format: strings.browse.daysFormat, days),
                        selected: draft.addedWithinDays == days
                    ) {
                        draft.addedWithinDays = days
                    }
                }
            }
        }
    }

    private var addedDayOptions: [Int] {
        var values = Self.addedOptions
        if let current = draft.addedWithinDays, !values.contains(current) {
            values.append(current)
        }
        return values
    }

    @ViewBuilder
    private var metadataSection: some View {
        section(title: strings.browse.filterMetadata) {
            chipFlow {
                choiceChip(strings.browse.all, selected: draft.unmatched == nil) {
                    draft.unmatched = nil
                }
                choiceChip(strings.browse.filterUnmatched, selected: draft.unmatched == true) {
                    draft.unmatched = true
                }
                choiceChip(strings.browse.filterMatchedOrArt, selected: draft.unmatched == false) {
                    draft.unmatched = false
                }
            }
        }
    }

    @ViewBuilder
    private var titleSection: some View {
        section(title: strings.browse.filterTitle) {
            MarinerField(label: strings.browse.filterTitle) {
                TextField(strings.browse.filterTitleValue, text: $draft.titleText)
                    .autocorrectionDisabled()
                    .accessibilityLabel(strings.browse.filterTitleValue)
            }
        }
    }

    @ViewBuilder
    private var genreSection: some View {
        let options = genreOptions
        section(title: strings.browse.filterGenre) {
            if options.isEmpty {
                if genres.isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .tint(MarinerPalette.accent)
                } else {
                    Text(strings.browse.noFilters)
                        .font(.footnote)
                        .foregroundStyle(MarinerPalette.textMuted)
                }
            } else {
                chipFlow {
                    ForEach(options, id: \.id) { option in
                        choiceChip(option.name, selected: draft.genres.contains(option.id)) {
                            draft.toggleGenre(option.id)
                        }
                    }
                }
            }
        }
    }

    private var genreOptions: [(id: String, name: String)] {
        var options: [(id: String, name: String)] = genres.genres.map { ($0.id, strings.genreName($0)) }
        for id in draft.genres where !options.contains(where: { $0.id == id }) {
            options.append((id, id))
        }
        return options
    }

    @ViewBuilder
    private var yearSection: some View {
        section(title: strings.browse.filterYear) {
            rangeFields(
                title: strings.browse.filterYear,
                fromText: $draft.yearFromText,
                toText: $draft.yearToText,
                decimal: false
            )
        }
    }

    @ViewBuilder
    private var ratingSection: some View {
        section(title: strings.browse.filterRating) {
            rangeFields(
                title: strings.browse.filterRating,
                fromText: $draft.ratingMinText,
                toText: $draft.ratingMaxText,
                decimal: true
            )
        }
    }

    @ViewBuilder
    private var marinerScoreSection: some View {
        section(title: strings.browse.filterMarinerScore) {
            rangeFields(
                title: strings.browse.filterMarinerScore,
                fromText: $draft.marinerScoreMinText,
                toText: $draft.marinerScoreMaxText,
                decimal: true
            )
        }
    }

    @ViewBuilder
    private var contentRatingSection: some View {
        section(title: strings.browse.filterContentRating) {
            chipFlow {
                ForEach(Self.contentRatings, id: \.self) { rating in
                    choiceChip(rating, selected: draft.contentRatings.contains(rating)) {
                        draft.toggleContentRating(rating)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var librarySection: some View {
        let options = libraryOptions
        section(title: strings.browse.filterLibrary) {
            if options.isEmpty {
                Text(strings.browse.noFilters)
                    .font(.footnote)
                    .foregroundStyle(MarinerPalette.textMuted)
            } else {
                chipFlow {
                    ForEach(options, id: \.id) { option in
                        choiceChip(option.name, selected: draft.libraries.contains(option.id)) {
                            draft.toggleLibrary(option.id)
                        }
                    }
                }
            }
        }
    }

    private var libraryOptions: [(id: String, name: String)] {
        var options: [(id: String, name: String)] = []
        if case let .loaded(feed)? = home?.state {
            let available = section.map { feed.libraries(in: $0) } ?? feed.videoLibraries
            options = available.map { ($0.id, $0.name) }
        }
        for id in draft.libraries where !options.contains(where: { $0.id == id }) {
            options.append((id, id))
        }
        return options
    }

    @ViewBuilder
    private var personSection: some View {
        let selected = draft.people
        section(title: strings.browse.filterPerson) {
            VStack(alignment: .leading, spacing: 10) {
                if !selected.isEmpty {
                    chipFlow {
                        ForEach(selected, id: \.self) { id in
                            selectedPersonChip(id: id)
                        }
                    }
                }
                MarinerField(label: strings.browse.filterPerson) {
                    TextField(strings.browse.filterPersonPlaceholder, text: $personQuery)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .accessibilityLabel(strings.browse.filterPerson)
                }
                if peopleSearch.isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .tint(MarinerPalette.accent)
                } else if let error = peopleSearch.errorMessage, peopleSearch.people.isEmpty {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(MarinerPalette.error)
                } else if !peopleSearch.people.isEmpty {
                    chipFlow {
                        ForEach(peopleSearch.people) { person in
                            choiceChip(person.name, selected: selected.contains(person.id)) {
                                togglePerson(id: person.id, name: person.name)
                            }
                        }
                    }
                }
            }
        }
    }

    private func selectedPersonChip(id: String) -> some View {
        let name = personNames[id] ?? nameLookup.personNames[id] ?? id
        return Button {
            draft.togglePerson(id)
        } label: {
            HStack(spacing: 5) {
                Text(name)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
                    .accessibilityHidden(true)
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(MarinerPalette.onPrimary)
            .padding(.horizontal, MarinerSpacing.md)
            .frame(minHeight: 44)
            .frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : nil, alignment: .leading)
            .background(Capsule().fill(MarinerPalette.accent))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(format: strings.browse.removeFilterNamedFormat, name))
    }

    private func togglePerson(id: String, name: String) {
        if !draft.people.contains(id) { personNames[id] = name }
        draft.togglePerson(id)
    }

    @ViewBuilder
    private var providerScoreSection: some View {
        section(title: strings.browse.filterProviderScore) {
            VStack(alignment: .leading, spacing: 10) {
                menuField(
                    label: strings.browse.filterProviderScore,
                    value: providerLabel(draft.provider),
                    selected: draft.provider,
                    options: providerMenuOptions.map { ($0, providerLabel($0)) },
                    onSelect: selectProvider
                )
                menuField(
                    label: strings.browse.scoreMetricLabel,
                    value: metricLabel(draft.metric),
                    selected: draft.metric,
                    options: metricMenuOptions.map { ($0, metricLabel($0)) },
                    onSelect: { draft.metric = $0 }
                )
                MarinerField(label: strings.browse.scoreThresholdLabel) {
                    TextField("0-100", text: $draft.providerThresholdText)
                        .keyboardType(.decimalPad)
                        .accessibilityLabel(strings.browse.scoreThresholdLabel)
                }
            }
        }
    }

    private var providerMenuOptions: [String] {
        var values = Self.providerOptions
        if !draft.provider.isEmpty, !values.contains(draft.provider) {
            values.append(draft.provider)
        }
        return values
    }

    private var metricMenuOptions: [String] {
        var values = BrowseScoreMetric.allCases.map(\.rawValue)
        if !draft.metric.isEmpty, !values.contains(draft.metric) {
            values.append(draft.metric)
        }
        return values
    }

    private func providerLabel(_ provider: String) -> String {
        switch provider {
        case "tmdb": strings.browse.scoreProviderTmdb
        case "tvdb": strings.browse.scoreProviderTvdb
        default: provider
        }
    }

    private func metricLabel(_ metric: String) -> String {
        BrowseScoreMetric(rawValue: metric)?.label(in: strings) ?? metric
    }

    private func selectProvider(_ provider: String) {
        draft.provider = provider
        if provider == "tvdb" {
            draft.metric = BrowseScoreMetric.popularity.rawValue
        } else if provider == "tmdb" {
            draft.metric = BrowseScoreMetric.userRating.rawValue
        }
    }

    @ViewBuilder
    private var moreSection: some View {
        section(title: strings.browse.filterMore) {
            VStack(alignment: .leading, spacing: 10) {
                textField(label: strings.browse.filterCompany, placeholder: strings.browse.filterCompanyValue, text: $draft.companyText)
                textField(label: strings.browse.filterNetwork, placeholder: strings.browse.filterNetworkValue, text: $draft.networkText)
                textField(label: strings.browse.filterLanguage, placeholder: strings.browse.filterLanguageValue, text: $draft.languageText)
                textField(label: strings.browse.filterCountry, placeholder: strings.browse.filterCountryValue, text: $draft.countryText)
                rangeFields(
                    title: strings.browse.sortFieldRuntime,
                    fromText: $draft.runtimeMinText,
                    toText: $draft.runtimeMaxText,
                    decimal: false
                )
            }
        }
    }

    private func textField(label: String, placeholder: String, text: Binding<String>) -> some View {
        MarinerField(label: label) {
            TextField(placeholder, text: text)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .accessibilityLabel(label)
        }
    }

    private func rangeFields(
        title: String,
        fromText: Binding<String>,
        toText: Binding<String>,
        decimal: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            textField(
                label: "\(title), \(strings.browse.rangeFrom)",
                placeholder: strings.browse.rangeFrom,
                text: fromText,
                decimal: decimal
            )
            textField(
                label: "\(title), \(strings.browse.rangeTo)",
                placeholder: strings.browse.rangeTo,
                text: toText,
                decimal: decimal
            )
        }
    }

    private func textField(
        label: String,
        placeholder: String,
        text: Binding<String>,
        decimal: Bool
    ) -> some View {
        MarinerField(label: label) {
            TextField(placeholder, text: text)
                .keyboardType(decimal ? .decimalPad : .numberPad)
                .accessibilityLabel(label)
        }
    }

    private func menuField(
        label: String,
        value: String,
        selected: String,
        options: [(value: String, label: String)],
        onSelect: @escaping (String) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption.weight(.semibold))
                .tracking(0.6)
                .textCase(.uppercase)
                .foregroundStyle(MarinerPalette.textMuted)
            Menu {
                ForEach(options, id: \.value) { option in
                    Button {
                        onSelect(option.value)
                    } label: {
                        if option.value == selected {
                            Label(option.label, systemImage: "checkmark")
                        } else {
                            Text(option.label)
                        }
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Text(value)
                        .font(MarinerTypography.body)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(MarinerTypography.captionSemibold)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, layout.density.cardPadding)
                .frame(minHeight: 50)
                .background(
                    RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                        .fill(MarinerPalette.surfaceContainer)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                        .stroke(MarinerPalette.outlineVariant.opacity(0.7), lineWidth: layout.focus.borderWidth)
                )
            }
            .accessibilityLabel(label)
            .accessibilityValue(value)
        }
    }

    @ViewBuilder
    private var validationMessage: some View {
        if let issue = draft.validationIssue {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(MarinerPalette.warning)
                    .accessibilityHidden(true)
                Text(issue.localizedMessage(in: strings))
                    .font(.footnote)
                    .foregroundStyle(MarinerPalette.error)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(MarinerSpacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .fill(MarinerPalette.error.opacity(0.1))
            )
            .accessibilityElement(children: .combine)
        }
    }

    private var actions: some View {
        VStack(spacing: 10) {
            Button(strings.browse.clearAll) {
                draft.reset()
            }
            .buttonStyle(SecondaryButtonStyle())
            .disabled(draft.isEmpty)
            .accessibilityLabel(strings.browse.clearAll)

            Button(strings.browse.apply) {
                guard let filter = draft.appliedFilter else { return }
                onApply(filter)
                dismiss()
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(draft.validationIssue != nil)
            .accessibilityLabel(strings.browse.apply)
        }
    }

    private func section<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(MarinerTypography.heading)
                .foregroundStyle(MarinerPalette.textFoam)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func chipFlow<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                content()
            }
        } else {
            FlowLayout(
                spacing: 8,
                mirrorForRightToLeft: layoutDirection == .rightToLeft
            ) {
                content()
            }
        }
    }

    private func choiceChip(
        _ label: String,
        selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if selected {
                    Image(systemName: "checkmark")
                        .font(.caption2.weight(.bold))
                        .accessibilityHidden(true)
                }
                Text(label)
                    .font(.footnote.weight(.semibold))
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(selected ? MarinerPalette.onPrimary : MarinerPalette.textFoam)
            .padding(.horizontal, MarinerSpacing.md)
            .frame(minHeight: 44)
            .frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : nil, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                    .fill(selected ? MarinerPalette.accent : MarinerPalette.surfaceContainer)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                    .stroke(
                        selected ? MarinerPalette.accent : MarinerPalette.outlineVariant.opacity(0.6),
                        lineWidth: layout.focus.borderWidth
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
