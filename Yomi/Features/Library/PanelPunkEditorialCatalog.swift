import SwiftUI

/// Full-width browse layout for collections and dated releases.
struct PanelPunkEditorialCatalog<Controls: View, Footer: View>: View {
    let title: String
    let icon: String
    let comics: [PanelPunkExternalComic]
    var groupByReleaseDate = false
    @ViewBuilder var controls: Controls
    @ViewBuilder var footer: Footer
    @Environment(\.yomiCanvas) private var canvas

    var body: some View {
        GeometryReader { geometry in
            let margin = YomiTokens.Layout.screenMargin
            let available = max(1, min(geometry.size.width - margin * 2, 1100))
            let count = max(2, Int((available + 14) / 160))
            let width = max(1, (available - CGFloat(count - 1) * 14) / CGFloat(count))
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    controls
                    if groupByReleaseDate {
                        let dates = Dictionary(grouping: comics) { $0.date ?? "" }
                        ForEach(dates.keys.sorted(by: >), id: \.self) { date in
                            VStack(alignment: .leading, spacing: 12) {
                                PanelPunkCaptionHeader(title: releaseHeading(date), icon: "calendar")
                                grid(dates[date] ?? [], columns: count, width: width)
                            }
                        }
                    } else {
                        grid(comics, columns: count, width: width)
                    }
                    footer
                }
                .frame(width: available, alignment: .leading)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(canvas.bg.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelPunkCaptionHeader(title: title, icon: icon, fontSize: 24)
            Text("\(comics.count) comics")
                .font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(alignment: .trailing) {
            HStack(spacing: 4) {
                ForEach(Array(comics.compactMap(\.cover).prefix(3).enumerated()), id: \.offset) { entry in
                    CoverImage(url: entry.element)
                        .frame(width: 56, height: 84)
                        .clipped()
                        .rotationEffect(.degrees(Double(entry.offset - 1) * 8))
                }
            }
            .opacity(0.16)
            .padding(.trailing, 8)
            .accessibilityHidden(true)
        }
        .background(canvas.surface1)
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private func grid(_ items: [PanelPunkExternalComic], columns: Int, width: CGFloat) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(width), spacing: 14, alignment: .topLeading), count: columns),
                  alignment: .leading, spacing: 20) {
            ForEach(items) { PanelPunkDiscoveryPoster(comic: $0, width: width) }
        }
    }

    private func releaseHeading(_ date: String) -> String {
        guard !date.isEmpty else { return "Release date unavailable" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: date)?.formatted(.dateTime.month(.wide).day().year()) ?? date
    }
}

struct PanelPunkEssentialsView: View {
    @State private var query = ""

    var body: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let titles = PanelPunkDiscovery.essentials.filter { term.isEmpty || $0.title.localizedCaseInsensitiveContains(term) }
        PanelPunkEditorialCatalog(title: "Essentials", icon: "star", comics: titles) {
            TextField("Search Essentials", text: $query).textFieldStyle(.roundedBorder)
        } footer: {
            if titles.isEmpty { ContentUnavailableView.search(text: term) }
        }
    }
}

struct PanelPunkReleaseCatalog: View {
    @State private var comics: [PanelPunkExternalComic]
    let needsRefresh: Bool
    @State private var loading = false
    @State private var loadError: String?
    @State private var attempt = 0
    @State private var format = "All"
    @State private var search = ""

    init(comics: [PanelPunkExternalComic], needsRefresh: Bool) {
        _comics = State(initialValue: comics)
        self.needsRefresh = needsRefresh
    }

    private var results: [PanelPunkExternalComic] {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return comics.filter { comic in
            (format == "All" || (comic.tradePaperback == true ? format == "TPBs" : format == "Issues"))
                && (term.isEmpty || comic.title.localizedCaseInsensitiveContains(term))
        }
    }

    var body: some View {
        PanelPunkEditorialCatalog(title: "New Releases", icon: "calendar", comics: results, groupByReleaseDate: true) {
            VStack(alignment: .leading, spacing: 12) {
                TextField("Search the last 21 days", text: $search).textFieldStyle(.roundedBorder)
                Picker("Format", selection: $format) {
                    ForEach(["All", "Issues", "TPBs"], id: \.self) { Text($0).tag($0) }
                }.pickerStyle(.segmented)
            }
        } footer: {
            if loading { ProgressView("Loading releases…").font(.subheadline) }
            if let loadError {
                Text(loadError).font(.footnote).foregroundStyle(.secondary)
                Button("Retry") { attempt += 1 }.buttonStyle(.bordered)
            } else if results.isEmpty && !loading {
                ContentUnavailableView("No releases found", systemImage: "calendar",
                                       description: Text("Try another title or format."))
            }
        }
        .task(id: attempt) {
            guard needsRefresh || attempt > 0 else { return }
            loading = true
            loadError = nil
            defer { if !Task.isCancelled { loading = false } }
            do {
                let releases = try await PanelPunkDiscovery.releases(fresh: attempt > 0) { items in
                    if !Task.isCancelled { comics = items }
                }
                if !Task.isCancelled { comics = releases }
            } catch {
                if !Task.isCancelled { loadError = error.localizedDescription }
            }
        }
    }
}


// MARK: - Release discovery settings and calendar
struct PanelPunkPullboxSettings: View {
    @AppStorage("ppPullboxReleasesEnabled") private var enabled = false
    @AppStorage("ppReleaseRatingOverlay") private var ratingOverlay = false

    var body: some View {
        List {
            Section {
                Toggle("Use Pullbox release feeds", isOn: $enabled)
                Toggle("Community rating on covers", isOn: $ratingOverlay)
            } footer: {
                Text("Optional third-party release discovery using public Pullbox data. Current and upcoming feeds refresh at most once daily after a successful request. Provider errors preserve cached weeks. Metron remains available for new releases. No credentials or library data are sent to Pullbox.")
            }
            Section {
                Link("Pullbox documentation", destination: URL(string: "https://pullbox.app/docs/using-pullbox/whats-new")!)
                Link("League of Comic Geeks", destination: URL(string: "https://leagueofcomicgeeks.com/")!)
            } footer: {
                Text("This is an experimental integration; third-party usage permission and limits have not been independently confirmed. Enable only if you are authorized to use the service. Cover and release data are attributed to Pullbox / League of Comic Geeks.")
            }
        }
        .navigationTitle("Release Discovery")
    }
}

struct PanelPunkPullboxShelf: View {
    let title: String
    let size: Int
    @AppStorage("ppPullboxReleasesEnabled") private var enabled = false
    @State private var comics: [PanelPunkExternalComic] = []
    @State private var status: String?
    @State private var loading = false
    @State private var day = Calendar.current.startOfDay(for: Date())
    private var width: CGFloat { PanelPunkShelfSize.width(size, base: 135) }
    private var icon: String {
        switch title {
        case "Most Anticipated": "chart.bar"
        case "New Series": "sparkles"
        default: "calendar.badge.clock"
        }
    }

    var body: some View {
        if enabled {
            PanelPunkShelf {
                NavigationLink {
                    PanelPunkPullboxCalendar(initialMode: title)
                } label: {
                    PanelPunkVerticalShelfLabel(title: title, icon: icon, height: width * 1.5)
                }.buttonStyle(.plain)
            } content: {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(comics.prefix(40)) { comic in
                        PanelPunkDiscoveryPoster(comic: comic, width: width)
                    }
                    if comics.isEmpty {
                        if loading { ProgressView("Loading releases…").frame(width: max(width, 160)) }
                        else { Text(status ?? "No matching releases").font(.footnote).foregroundStyle(.secondary).frame(width: max(width, 160)) }
                    } else {
                        NavigationLink {
                            PanelPunkPullboxCalendar(initialMode: title)
                        } label: {
                            VStack(spacing: 8) {
                                Image(systemName: "arrow.right.circle").font(.title2)
                                Text("Browse All").font(.caption.bold())
                            }
                            .frame(width: width * 0.75, height: width * 1.5)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                        }.buttonStyle(.plain)
                    }
                }
            }
            .task(id: day) { await load() }
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
                day = Calendar.current.startOfDay(for: Date())
            }
        }
    }

    private func load() async {
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        do {
            let weeks = try await PanelPunkPullbox.upcoming()
            let items = PanelPunkDiscovery.unique(weeks.flatMap { PanelPunkPullbox.comics($0) })
            guard !Task.isCancelled else { return }
            switch title {
            case "Most Anticipated":
                comics = items.sorted(by: PanelPunkPullbox.popularityOrder)
            case "New Series":
                comics = items.filter { $0.issue == "1" && $0.pullbox?.format == "Issues" }
                    .sorted(by: PanelPunkPullbox.popularityOrder)
            default:
                comics = items.sorted {
                    if $0.pullbox?.week != $1.pullbox?.week { return ($0.pullbox?.week ?? "") < ($1.pullbox?.week ?? "") }
                    return PanelPunkPullbox.popularityOrder($0, $1)
                }
            }
            status = nil
        } catch {
            if !Task.isCancelled { status = error.localizedDescription }
        }
    }
}

struct PanelPunkPullboxCalendar: View {
    @AppStorage("ppPullboxReleasesEnabled") private var enabled = false
    @State private var mode: String
    @State private var selectedWeek = "All weeks"
    @State private var publisher = "All publishers"
    @State private var format = "All"
    @State private var sorting: String
    @State private var query = ""
    @State private var comics: [PanelPunkExternalComic]
    @State private var currentWeek: String?
    @State private var upcomingWeeks = Set<String>()
    @State private var matched = Set<String>()
    @State private var loading = false
    @State private var errors: [String] = []
    @State private var attempt = 0

    init(initialMode: String = "Coming Soon", seed: [PanelPunkExternalComic] = []) {
        _mode = State(initialValue: initialMode)
        _sorting = State(initialValue: initialMode == "Most Anticipated" ? "Most pulled" : "Release date")
        _comics = State(initialValue: seed)
    }

    private var modes: [String] { ["New Releases", "Coming Soon", "Most Anticipated", "My Library", "New Series", "All Weeks"] }

    private var scope: [PanelPunkExternalComic] {
        let upcoming = comics.filter { comic in
            guard let week = comic.pullbox?.week else { return false }
            if !upcomingWeeks.isEmpty { return upcomingWeeks.contains(week) }
            if let currentWeek { return week > currentWeek }
            return false
        }
        switch mode {
        case "New Releases":
            if let currentWeek { return comics.filter { $0.pullbox?.week == currentWeek || $0.pullbox == nil } }
            return comics.filter { $0.pullbox == nil }
        case "My Library": return upcoming.filter { matched.contains($0.id) }
        case "New Series": return upcoming.filter { $0.issue == "1" && $0.pullbox?.format == "Issues" }
        case "All Weeks": return comics
        default: return upcoming
        }
    }
    private var weeks: [String] {
        Array(Set(scope.compactMap { $0.pullbox?.week ?? $0.date })).sorted()
    }
    private var publishers: [String] {
        Array(Set(scope.compactMap(\.publisher))).sorted()
    }
    private var results: [PanelPunkExternalComic] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return scope.filter { comic in
            (selectedWeek == "All weeks" || (comic.pullbox?.week ?? comic.date) == selectedWeek)
            && (publisher == "All publishers" || comic.publisher == publisher)
            && (format == "All" || (comic.pullbox?.format ?? (comic.tradePaperback == true ? "TPBs" : "Issues")) == format)
            && (term.isEmpty || comic.displayTitle.localizedCaseInsensitiveContains(term))
        }.sorted {
            switch sorting {
            case "Most pulled": return PanelPunkPullbox.popularityOrder($0, $1)
            case "Title": return $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending
            default:
                if $0.date != $1.date { return ($0.date ?? "") < ($1.date ?? "") }
                return PanelPunkPullbox.popularityOrder($0, $1)
            }
        }
    }

    var body: some View {
        PanelPunkEditorialCatalog(title: "Release Calendar", icon: "calendar", comics: results,
                                  groupByReleaseDate: false) {
            if enabled {
                VStack(alignment: .leading, spacing: 12) {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(modes, id: \.self) { option in
                                Button {
                                    mode = option
                                    selectedWeek = "All weeks"
                                    publisher = "All publishers"
                                    if option == "Most Anticipated" { sorting = "Most pulled" }
                                } label: {
                                    Text(option).font(.subheadline.weight(.semibold))
                                        .padding(.horizontal, 12).padding(.vertical, 8)
                                        .foregroundStyle(mode == option ? Color.white : Color.primary)
                                        .background(mode == option ? Color.red : Color.secondary.opacity(0.14), in: Capsule())
                                }.buttonStyle(.plain)
                            }
                        }
                    }.scrollIndicators(.hidden)
                    TextField("Search releases", text: $query).textFieldStyle(.roundedBorder)
                    ScrollView(.horizontal) {
                        HStack {
                            ForEach(["All weeks"] + weeks, id: \.self) { week in
                                Button {
                                    selectedWeek = week
                                } label: {
                                    Text(week).font(.caption.bold()).padding(9)
                                        .foregroundStyle(selectedWeek == week ? Color.white : Color.primary)
                                        .background(selectedWeek == week ? Color.red : Color.secondary.opacity(0.15), in: Capsule())
                                }.buttonStyle(.plain)
                            }
                        }
                    }.scrollIndicators(.hidden)
                    ViewThatFits(in: .horizontal) {
                        HStack { publisherMenu; formatMenu; sortMenu }
                        VStack(alignment: .leading) { publisherMenu; formatMenu; sortMenu }
                    }
                    if mode == "My Library" {
                        Text("Matched locally by known series ID, or compatible title, publisher and year. Uncertain editions may be omitted.").font(.caption).foregroundStyle(.secondary)
                    }
                    if mode == "New Series" {
                        Text("Upcoming issue #1 listings; this does not necessarily mean the character or franchise is new.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Pullbox is optional. Enable it in Release Discovery to browse upcoming weeks.")
                    NavigationLink("Release Discovery settings") { PanelPunkPullboxSettings() }
                }
            }
        } footer: {
            if enabled {
                if loading { ProgressView("Loading release feeds…") }
                if !errors.isEmpty {
                    Text(errors.joined(separator: "\n")).font(.footnote).foregroundStyle(.secondary)
                    Button("Retry when available") { attempt += 1 }.buttonStyle(.bordered)
                } else if results.isEmpty && !loading {
                    ContentUnavailableView("No matching releases", systemImage: "calendar", description: Text("Try another week or filter."))
                }
                Text("Release data: Pullbox / League of Comic Geeks. Dates may change. Cached weeks are retained for browsing.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .task(id: "\(enabled):\(attempt)") { if enabled { await load() } }
    }

    private var publisherMenu: some View {
        Picker("Publisher", selection: $publisher) {
            ForEach(["All publishers"] + publishers, id: \.self) { Text($0).tag($0) }
        }.pickerStyle(.menu)
    }
    private var formatMenu: some View {
        Picker("Format", selection: $format) {
            ForEach(["All", "Issues", "TPBs", "Collected editions", "Unclassified"], id: \.self) { Text($0).tag($0) }
        }.pickerStyle(.menu)
    }
    private var sortMenu: some View {
        Picker("Sort", selection: $sorting) {
            ForEach(["Release date", "Most pulled", "Title"], id: \.self) { Text($0).tag($0) }
        }.pickerStyle(.menu)
    }

    private func load() async {
        loading = true
        errors = []
        defer { if !Task.isCancelled { loading = false } }
        var seed = comics
        do {
            let week = try await PanelPunkPullbox.current()
            try Task.checkCancellation()
            currentWeek = week.store_date
            seed = PanelPunkPullbox.comics(week) + seed.filter { $0.pullbox?.week != week.store_date && $0.pullbox != nil }
        } catch {
            if !Task.isCancelled { errors.append("Current releases: " + error.localizedDescription) }
        }
        do {
            let upcoming = try await PanelPunkPullbox.upcoming()
            try Task.checkCancellation()
            upcomingWeeks = Set(upcoming.map(\.store_date))
            let items = upcoming.flatMap { PanelPunkPullbox.comics($0) }
            seed = items + seed.filter { !upcomingWeeks.contains($0.pullbox?.week ?? "") }
        } catch {
            if !Task.isCancelled { errors.append("Upcoming releases: " + error.localizedDescription) }
        }
        guard !Task.isCancelled else { return }
        comics = PanelPunkDiscovery.unique(seed + PanelPunkPullbox.history())
        let safe = SafeMode.filter
        let library = await Task.detached(priority: .userInitiated) {
            ((try? MangaQueries.fetchLibrary()) ?? []).filter(safe.allows)
        }.value
        guard !Task.isCancelled else { return }
        matched = PanelPunkPullbox.libraryMatches(comics, library: library)
    }
}
