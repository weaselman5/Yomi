import SwiftUI

/// Full-width browse layout for collections and dated releases.
struct PanelPunkEditorialCatalog<Controls: View, Footer: View>: View {
    let title: String
    let icon: String
    let comics: [PanelPunkExternalComic]
    var groupByReleaseDate = false
    var sidebar = false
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
                    if sidebar && available >= 600 {
                        let sideWidth = min(280, available * 0.32)
                        let gridWidth = available - sideWidth - 20
                        let columns = max(2, Int((gridWidth + 14) / 160))
                        HStack(alignment: .top, spacing: 20) {
                            grid(comics, columns: columns, width: (gridWidth - CGFloat(columns - 1) * 14) / CGFloat(columns))
                                .frame(width: gridWidth, alignment: .leading)
                            VStack(alignment: .leading, spacing: 12) { controls }.frame(width: sideWidth)
                        }
                    } else {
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
            if let description = PanelPunkBrowseCopy.description(title) {
                Text(description).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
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


// MARK: - Metadata providers

struct PanelPunkMetadataProvidersView: View {
    var body: some View {
        List {
            Section("Release discovery") {
                NavigationLink("Pullbox") { PanelPunkPullboxSettings() }
            }
            Section("Discovery and metadata") {
                NavigationLink("VerseDB") { PanelPunkProviderConnection(provider: "verse") }
                NavigationLink("Grand Comics Database") { PanelPunkProviderConnection(provider: "gcd") }
                NavigationLink("Metron / Comic Vine") { PanelPunkMetronSettings() }
                NavigationLink("Logo Comics") { PanelPunkLogoSettings() }
                NavigationLink("API Diagnostics") { PanelPunkDiagnostics() }
            }
            Section("Offline data") {
                NavigationLink("Offline Comic Database") { PanelPunkGCDSettings() }
                Text("Offline GCD is used only on this device. VerseDB is used for supported discovery directories when selected; other providers remain available.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.navigationTitle("Metadata Providers")
    }
}

struct PanelPunkProviderConnection: View {
    let provider: String
    @State private var input = ""
    @State private var status = ""
    @State private var busy = false
    @State private var saved = false
    @AppStorage("ppVersePrimary") private var preferred = false
    private var title: String { provider == "verse" ? "VerseDB" : "Grand Comics Database" }

    var body: some View {
        List {
            Section("Connection") {
                SecureField("API token", text: $input).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Save token") {
                    let token = input.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !token.isEmpty, PanelPunkProviderSecrets.save(provider, token: token) {
                        saved = true
                        input = ""
                        status = "Saved in Keychain."
                        if provider == "verse" { preferred = true }
                    } else { status = "Unable to save token." }
                }.disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy)
                Text(saved ? "Token stored in Keychain" : "No token saved").font(.caption)
                Button("Test connection") { Task { await test() } }
                    .disabled(busy || (provider == "verse" && !saved))
                if busy { ProgressView() }
                if !status.isEmpty { Text(status).font(.footnote) }
                if saved {
                    Button("Remove token", role: .destructive) {
                        PanelPunkProviderSecrets.remove(provider)
                        saved = false
                        if provider == "verse" { preferred = false }
                        status = "Token removed."
                    }.disabled(busy)
                }
            }
            if provider == "verse" {
                Section("Discovery") {
                    Toggle("Prefer VerseDB for supported directories", isOn: $preferred).disabled(!saved)
                    NavigationLink("Test Popular Catalog") { PanelPunkVersePopularityTest() }.disabled(!saved)
                    Link("Comic book data from VerseDB", destination: URL(string: "https://versedb.com/")!)
                    Link("API documentation", destination: URL(string: "https://versedb.com/api/docs")!)
                    Text("Personal use; catalog reads only. Cached requests are reused, with conservative request budgets and Retry-After protection. No background catalog mirroring. Existing metadata providers remain available.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Section("Grand Comics Database") {
                    Link("GCD API v2 documentation", destination: URL(string: "https://github.com/GrandComicsDatabase/gcd-django/wiki/API")!)
                    NavigationLink("Offline Comic Database") { PanelPunkGCDSettings() }
                    Text("The offline database needs no token. For online issue details, an optional GCD v2 token increases the request allowance. Obtain it using GCD's documented token authentication.")
                        .font(.caption).foregroundStyle(.secondary)
                    PanelPunkGCDCredit()
                }
            }
        }
        .navigationTitle(title)
        .onAppear { saved = !PanelPunkProviderSecrets.read(provider).isEmpty }
    }

    private func test() async {
        busy = true
        defer { busy = false }
        do {
            if provider == "verse" {
                let _: [PanelPunkVerse.Name] = try await PanelPunkVerse.request("publishers", query: [.init(name: "limit", value: "1")], fresh: true)
            } else {
                let sample = PanelPunkExternalComic(id: "gcd:issue:256114", title: "Batman: Dark Victory", issue: "12")
                _ = try await PanelPunkGCD.onlineIssue(256114, fallback: sample, fresh: true)
            }
            status = "Connection successful."
        } catch { status = error.localizedDescription }
    }
}

struct PanelPunkVerseCredit: View {
    var body: some View {
        Link("Comic book data from VerseDB", destination: URL(string: "https://versedb.com/")!)
            .font(.caption).frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PanelPunkGCDCredit: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Link("Data from Grand Comics Database™", destination: URL(string: "https://www.comics.org/")!)
            Link("CC BY-SA 4.0", destination: URL(string: "https://creativecommons.org/licenses/by-sa/4.0/")!)
            Link("Compact extract by Paperbunkr (subset, normalized for matching)", destination: URL(string: "https://github.com/heisehis/paperbunkr-gcd-data")!)
            Text("GCD does not endorse this app or extract.").foregroundStyle(.secondary)
        }.font(.caption).frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PanelPunkGCDSettings: View {
    @State private var installed = PanelPunkGCD.installed
    @State private var busy = false
    @State private var status = ""
    @State private var confirm = false

    var body: some View {
        List {
            Section("Offline database") {
                Text(installed ? "Installed · \(PanelPunkGCD.dumpDate)" : "Not installed")
                Text("33.7 MB download · about 98 MB installed · 2.2 million issues. Contains publication data and series relationships, not covers or creator credits.")
                    .font(.footnote).foregroundStyle(.secondary)
                Button(installed ? "Reinstall verified database" : "Download Offline Comic Database") {
                    Task { await install() }
                }.disabled(busy)
                if busy { ProgressView("Downloading and verifying…") }
                if !status.isEmpty { Text(status).font(.footnote) }
                if installed {
                    NavigationLink("Browse historical series") { PanelPunkGCDBrowse() }
                    Button("Remove offline database", role: .destructive) { confirm = true }.disabled(busy)
                }
            }
            Section("Data and licensing") { PanelPunkGCDCredit() }
        }
        .navigationTitle("Offline Comic Database")
        .confirmationDialog("Remove the offline index?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Remove database", role: .destructive) {
                do { try PanelPunkGCD.remove(); installed = false; status = "Offline index removed." }
                catch { status = error.localizedDescription }
            }
        } message: { Text("Your library and reading progress will not change.") }
    }

    private func install() async {
        busy = true
        defer { busy = false; installed = PanelPunkGCD.installed }
        do {
            try await Task.detached(priority: .utility) { try await PanelPunkGCD.install() }.value
            status = "Verified offline database installed."
        } catch { status = error.localizedDescription }
    }
}

struct PanelPunkGCDBrowse: View {
    @State private var query = ""
    @State private var items: [PanelPunkGCDSeries] = []
    @State private var status = ""
    @State private var page = 1
    @State private var hasMore = false
    @State private var loading = false

    var body: some View {
        List {
            Section {
                if let blurb = PanelPunkBrowseCopy.description("Historical Comics") {
                    Text(blurb).font(.subheadline).foregroundStyle(.secondary)
                }
                PanelPunkGCDCredit()
                if PanelPunkGCD.installed {
                    TextField("Search historical series", text: $query).textFieldStyle(.roundedBorder)
                    Text("Search by beginning of series name. No API calls.").font(.caption).foregroundStyle(.secondary)
                } else {
                    NavigationLink("Download offline database") { PanelPunkGCDSettings() }
                }
                if !status.isEmpty { Text(status).font(.caption) }
            }
            ForEach(items) { series in
                NavigationLink {
                    PanelPunkGCDSeriesView(series: series)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(series.name).font(.headline)
                        Text([series.year.map(String.init), series.publisher, series.count.map { "\($0) issues" }].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            PanelPunkBrowsePagination(page: $page, lastPage: nil, hasMore: hasMore, loading: loading)
        }
        .navigationTitle("Historical Comics")
        .onChange(of: query) { _, _ in items = []; page = 1; hasMore = false }
        .task(id: "\(query):\(page)") {
            guard PanelPunkGCD.installed else { return }
            loading = true
            defer { if !Task.isCancelled { loading = false } }
            let term = query, number = page
            do {
                try await Task.sleep(for: .milliseconds(350))
                let result = try await Task.detached(priority: .userInitiated) { try PanelPunkGCD.search(term, page: number) }.value
                try Task.checkCancellation()
                items = result
                hasMore = result.count == 50
                status = result.isEmpty && number == 1 && term.count >= 2 ? "No matching series" : ""
            } catch { if !Task.isCancelled { status = error.localizedDescription } }
        }
    }
}

struct PanelPunkGCDSeriesView: View {
    let series: PanelPunkGCDSeries
    var libraryComic: Manga? = nil
    @State private var issues: [PanelPunkGCDIssue] = []
    @State private var bonds: [PanelPunkGCDBond] = []
    @State private var missing = Set<Int>()
    @State private var missingOnly = false
    @State private var hasComparison = false
    @State private var status = ""

    var body: some View {
        List {
            Section {
                Text(series.name).font(.title2.bold())
                Text([series.publisher, series.year.map(String.init), series.count.map { "\($0) catalog issues" }].compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline)
                Link("View series on GCD", destination: URL(string: "https://www.comics.org/series/\(series.id)/")!)
                PanelPunkGCDCredit()
                if !status.isEmpty { Text(status).font(.footnote) }
            }
            if !bonds.isEmpty {
                Section("Series Timeline") {
                    ForEach(bonds) { bond in
                        NavigationLink {
                            AnyView(PanelPunkGCDSeriesView(series: bond.series))
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(bond.direction + " · " + bond.series.name).font(.headline)
                                Text(bond.type.replacingOccurrences(of: "_", with: " ")).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            Section("Issues") {
                if hasComparison {
                    Toggle("Only potentially missing issues (\(missing.count))", isOn: $missingOnly)
                    Text("Compared against saved issue numbers from your source. Differences in numbering, specials or editions may produce false matches.").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(missingOnly ? issues.filter { missing.contains($0.id) } : issues) { issue in
                    NavigationLink {
                        PanelPunkExternalDetail(comic: PanelPunkExternalComic(id: "gcd:issue:\(issue.id)", title: series.name,
                            seriesTitle: series.name, seriesID: "gcd:series:\(series.id)", year: series.year,
                            issue: issue.number, date: issue.date, publisher: series.publisher))
                    } label: {
                        HStack {
                            Text("#" + issue.number)
                            Spacer()
                            if missing.contains(issue.id) { Text("Not in saved list").font(.caption).foregroundStyle(.secondary) }
                            Text(issue.date ?? "").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("Series Timeline")
        .task(id: series.id) {
            let id = series.id
            let mangaId = libraryComic?.id
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    let records = try PanelPunkGCD.issues(id)
                    let relations = try PanelPunkGCD.bonds(id)
                    let chapters = try mangaId.map { try ChapterQueries.fetchAll(mangaId: $0) } ?? []
                    let numbers = Set(chapters.compactMap(\.chapterNumber).filter(\.isFinite))
                    let missing = Set(records.compactMap { record -> Int? in
                        guard let number = Double(record.number), number.isFinite, !numbers.contains(number) else { return nil }
                        return record.id
                    })
                    return (records, relations, missing, !chapters.isEmpty)
                }.value
                try Task.checkCancellation()
                issues = result.0; bonds = result.1; missing = result.2; hasComparison = result.3
            } catch { if !Task.isCancelled { status = error.localizedDescription } }
        }
    }
}

struct PanelPunkGCDLibraryLink: View {
    let manga: Manga
    @State private var match: PanelPunkGCDSeries?
    @State private var checked = false

    var body: some View {
        Group {
            if let match {
                NavigationLink {
                    PanelPunkGCDSeriesView(series: match, libraryComic: manga)
                } label: {
                    Label("Series Timeline & Missing Issues", systemImage: "clock.arrow.circlepath")
                }
            } else if checked {
                NavigationLink {
                    PanelPunkGCDBrowse()
                } label: {
                    Label("Browse GCD series", systemImage: "books.vertical")
                }
            }
        }
        .task(id: manga.id) {
            guard PanelPunkGCD.installed else { return }
            let title = manga.title
            let year = ComicMigrationMatch(title).year.flatMap(Int.init)
                ?? PanelPunkMetron.publicationYear(manga).flatMap { Int($0.prefix(4)) }
            let result = try? await Task.detached(priority: .utility) { try PanelPunkGCD.match(title, year: year) }.value
            if !Task.isCancelled { match = result; checked = true }
        }
    }
}

// MARK: - VerseDB discovery

struct PanelPunkVerseDirectory: View {
    let title: String
    let path: String
    var entityPath: String? = nil
    var parent: PanelPunkVerse.Name? = nil
    @State private var query = ""
    @State private var page = 1
    @State private var items: [PanelPunkVerse.Name] = []
    @State private var selected: PanelPunkVerse.Name?
    @State private var status: String?
    @State private var loading = false
    @State private var lastPage: Int?
    @State private var total: Int?
    @State private var hasMore = false
    @State private var retry = 0
    @Environment(\.yomiCanvas) private var canvas

    private var kind: String { entityPath ?? path }
    private var icon: String {
        switch kind {
        case "teams": "person.3"
        case "story-arcs": "point.3.connected.trianglepath.dotted"
        case "universes": "globe.americas"
        case "creators": "person.crop.rectangle"
        default: "person.crop.circle"
        }
    }

    var body: some View {
        Group {
            if let selected, ["characters", "teams", "creators"].contains(kind) {
                PanelPunkVerseIssuesView(title: selected.label, path: "\(kind)/\(selected.id)/issues",
                                         entry: selected, entityPath: kind, directoryFilters: AnyView(filters),
                                         onBrowseNames: { self.selected = nil })
                    .id(selected.id)
            } else {
                PanelPunkCollectionTitles(name: title, titles: [], external: [],
                                          extraFilters: AnyView(filters), directoryResults: AnyView(results))
            }
        }
        .onChange(of: query) { _, _ in selected = nil; items = []; page = 1; hasMore = false; lastPage = nil; total = nil }
        .task(id: "\(query):\(page):\(retry)") {
            loading = true
            defer { if !Task.isCancelled { loading = false } }
            let term = query, number = page
            do {
                if number == 1 { try await Task.sleep(for: .milliseconds(650)) }
                let result = try await PanelPunkVerse.namePage(path, query: term, page: number, fresh: retry > 0)
                try Task.checkCancellation()
                items = result.data
                lastPage = result.meta?.last_page
                total = result.meta?.total
                hasMore = lastPage.map { number < $0 } ?? (result.data.count == 40)
                status = nil
            } catch { if !Task.isCancelled { status = error.localizedDescription } }
        }
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Search names", text: $query).textFieldStyle(.roundedBorder)
            if selected != nil {
                Button("Browse all names", systemImage: "square.grid.2x2") { selected = nil }
                    .buttonStyle(.bordered).tint(.red)
            }
            if ["characters", "teams", "creators"].contains(kind), !items.isEmpty {
                Picker("Name", selection: Binding<Int?>(get: { selected?.id }, set: { id in
                    selected = items.first { $0.id == id }
                })) {
                    Text("All names").tag(nil as Int?)
                    ForEach(items) { Text($0.label).tag(Optional($0.id)) }
                }.pickerStyle(.menu)
            }
            PanelPunkBrowsePagination(page: $page, lastPage: lastPage, hasMore: hasMore, loading: loading)
            if let status {
                Text(status).font(.caption)
                Button("Retry") { retry += 1 }
            }
            PanelPunkVerseCredit()
        }
    }

    private var results: some View {
        ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 14) {
                PanelPunkCaptionHeader(title: title, icon: icon, fontSize: 22).id("verseNamesTop")
                if let blurb = PanelPunkBrowseCopy.description(title) {
                    Text(blurb).font(.subheadline).foregroundStyle(.secondary)
                }
                if let parent {
                    if let text = parent.description ?? parent.biography, !text.isEmpty { PanelPunkSynopsis(text) }
                    Text("Story arcs in this universe").font(.headline)
                }
                Text(total.map { "\($0.formatted()) names · Choose one to explore" } ?? "\(items.count) names")
                    .font(.caption).foregroundStyle(.secondary)
                PanelPunkVerseCredit()
                PanelPunkBrowsePagination(page: $page, lastPage: lastPage, hasMore: hasMore, loading: loading)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 105, maximum: 170), spacing: 12)], spacing: 14) {
                    ForEach(items) { entry in
                        if ["characters", "teams", "creators"].contains(kind) {
                            Button { selected = entry } label: { card(entry) }.buttonStyle(.plain)
                        } else {
                            NavigationLink { AnyView(PanelPunkVerseEntityView(path: kind, entry: entry)) } label: { card(entry) }.buttonStyle(.plain)
                        }
                    }
                }
                if loading { ProgressView("Loading names…").frame(maxWidth: .infinity).padding() }
                else if let status {
                    Text(status).font(.footnote).foregroundStyle(.secondary)
                    Button("Retry") { retry += 1 }.buttonStyle(.bordered).tint(.red)
                } else if items.isEmpty {
                    ContentUnavailableView("No matching names", systemImage: icon)
                }
                PanelPunkBrowsePagination(page: $page, lastPage: lastPage, hasMore: hasMore, loading: loading)
                if PanelPunkProviderSecrets.read("verse").isEmpty {
                    NavigationLink("Connect VerseDB") { PanelPunkProviderConnection(provider: "verse") }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onChange(of: page) { _, _ in selected = nil; proxy.scrollTo("verseNamesTop", anchor: .top) }
        }
    }

    private func card(_ entry: PanelPunkVerse.Name) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            RoundedRectangle(cornerRadius: 9).fill(canvas.surface1)
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let cover = entry.cover {
                        CoverImage(url: cover).frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
                    } else { Image(systemName: icon).font(.largeTitle).foregroundStyle(.red) }
                }.clipShape(RoundedRectangle(cornerRadius: 9))
            Text(entry.label).font(.caption.weight(.semibold)).foregroundStyle(.primary)
                .lineLimit(2, reservesSpace: true).frame(maxWidth: .infinity, alignment: .leading)
        }.contentShape(Rectangle())
    }
}

struct PanelPunkVerseEntityView: View {
    let path: String
    let entry: PanelPunkVerse.Name
    @State private var detail: PanelPunkVerse.Name?
    @State private var loading = false
    @State private var error: String?
    @State private var attempt = 0

    var body: some View {
        if ["characters", "teams", "creators"].contains(path) {
            PanelPunkVerseIssuesView(title: entry.label, path: "\(path)/\(entry.id)/issues", entry: entry, entityPath: path)
        } else if path == "universes" {
            AnyView(PanelPunkVerseDirectory(title: entry.label, path: "universes/\(entry.id)/story-arcs",
                                           entityPath: "story-arcs", parent: entry))
        } else {
            PanelPunkCollectionTitles(name: entry.label, titles: [], external: [],
                extraFilters: AnyView(arcFilters), directoryResults: AnyView(arcProfile))
            .task(id: attempt) {
                loading = true
                defer { if !Task.isCancelled { loading = false } }
                do {
                    let result: PanelPunkVerse.Name = try await PanelPunkVerse.request("\(path)/\(entry.id)", fresh: attempt > 0)
                    if !Task.isCancelled { detail = result; error = nil }
                } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            }
        }
    }

    private var arcFilters: some View {
        VStack(alignment: .leading, spacing: 10) {
            PanelPunkVerseCredit()
            NavigationLink("Find related comics") { PanelPunkDirectoryView(directory: .arcs, initialQuery: entry.label) }
            if error != nil { Button("Retry") { attempt += 1 } }
        }
    }

    private var arcProfile: some View {
        VStack(alignment: .leading, spacing: 14) {
            PanelPunkCaptionHeader(title: entry.label, icon: "point.3.connected.trianglepath.dotted", fontSize: 22)
            if let cover = (detail ?? entry).cover {
                CoverImage(url: cover).frame(width: 112, height: 160).clipped().clipShape(RoundedRectangle(cornerRadius: 8))
            }
            if let text = (detail ?? entry).description ?? (detail ?? entry).biography { PanelPunkSynopsis(text) }
            if loading { ProgressView("Loading story arc…") }
            if let error { Text(error).font(.footnote).foregroundStyle(.secondary) }
            PanelPunkVerseCredit()
            Text("Find the issues in this storyline using the existing Story Arcs provider. VerseDB does not currently supply a complete issue list for every arc.")
                .font(.subheadline).foregroundStyle(.secondary)
            NavigationLink { PanelPunkDirectoryView(directory: .arcs, initialQuery: entry.label) } label: {
                Label("Find related comics", systemImage: "books.vertical")
            }.buttonStyle(.borderedProminent).tint(.red)
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PanelPunkVerseIssuesView: View {
    let title: String
    var path = "issues"
    var keyOnly = false
    var entry: PanelPunkVerse.Name? = nil
    var entityPath: String? = nil
    var directoryFilters: AnyView? = nil
    var onBrowseNames: (() -> Void)? = nil
    @State private var lastPage: Int?
    @State private var total: Int?
    @State private var query = ""
    @State private var items: [PanelPunkExternalComic] = []
    @State private var detail: PanelPunkVerse.Name?
    @State private var page = 1
    @State private var loading = false
    @State private var hasMore = false
    @State private var error: String?
    @State private var retry = 0

    var body: some View {
        PanelPunkCollectionTitles(name: title, titles: [], external: items,
            extraFilters: AnyView(filters), resultsHeader: AnyView(header), resultsFooter: AnyView(footer))
        .onChange(of: query) { _, _ in items = []; page = 1; hasMore = false; lastPage = nil; total = nil }
        .task(id: "\(query):\(page):\(retry)") {
            loading = true
            defer { if !Task.isCancelled { loading = false } }
            let number = page
            do {
                if path == "issues" { try await Task.sleep(for: .milliseconds(650)) }
                let result = try await PanelPunkVerse.issuePage(path: path, query: query, page: number, keyOnly: keyOnly, fresh: retry > 0)
                try Task.checkCancellation()
                items = PanelPunkDiscovery.unique(result.0)
                lastPage = result.1?.last_page
                total = result.1?.total
                hasMore = lastPage.map { number < $0 } ?? (result.2 == 20)
                error = nil
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let directoryFilters { directoryFilters; Divider() }
            if path == "issues" { TextField("Search issues", text: $query).textFieldStyle(.roundedBorder) }
            if let total { Text("\(total.formatted()) catalog results").font(.caption) }
            PanelPunkBrowsePagination(page: $page, lastPage: lastPage, hasMore: hasMore, loading: loading)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            PanelPunkVerseCredit()
            if let onBrowseNames { Button("Browse all names", systemImage: "square.grid.2x2", action: onBrowseNames).buttonStyle(.bordered).tint(.red) }
            if let entry, let entityPath {
                if let cover = (detail ?? entry).cover {
                    CoverImage(url: cover).frame(width: 100, height: 130).clipped().clipShape(RoundedRectangle(cornerRadius: 8))
                }
                if let text = (detail ?? entry).description ?? (detail ?? entry).biography { PanelPunkSynopsis(text) }
                if detail == nil {
                    Button("Load profile details") {
                        Task {
                            let result: PanelPunkVerse.Name? = try? await PanelPunkVerse.request("\(entityPath)/\(entry.id)")
                            detail = result
                        }
                    }.buttonStyle(.bordered).tint(.red)
                }
            }
            if let total { Text("\(total.formatted()) catalog results · Page \(page)").font(.caption).foregroundStyle(.secondary) }
            PanelPunkBrowsePagination(page: $page, lastPage: lastPage, hasMore: hasMore, loading: loading)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var footer: some View {
        if loading { ProgressView("Loading issues…").padding() }
        if let error { Text(error).font(.caption); Button("Retry") { retry += 1 }.buttonStyle(.bordered).tint(.red) }
        if !loading && items.isEmpty && error == nil { ContentUnavailableView("No matching issues", systemImage: "book.closed") }
        PanelPunkBrowsePagination(page: $page, lastPage: lastPage, hasMore: hasMore, loading: loading)
    }
}

struct PanelPunkVerseIssueExtras: View {
    let id: Int
    @State private var variants: [PanelPunkVerse.Variant] = []
    @State private var reasons: [PanelPunkVerse.Reason] = []
    @State private var category = "All"
    @State private var variantMessage = ""
    @State private var reasonMessage = ""
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PanelPunkVerseCredit()
            PanelPunkCaptionHeader(title: "Key Issue Details", icon: "key")
            Button("Load key reasons") { Task { await loadReasons() } }.buttonStyle(.bordered).disabled(busy)
            if !reasons.isEmpty {
                Picker("Key reason category", selection: $category) {
                    ForEach(["All"] + Array(Set(reasons.compactMap(\.category))).sorted(), id: \.self) {
                        Text($0.capitalized).tag($0)
                    }
                }.pickerStyle(.menu)
            }
            ForEach(reasons.filter { category == "All" || $0.category == category }) { reason in
                VStack(alignment: .leading, spacing: 3) {
                    Text(reason.name ?? "Key issue").font(.headline)
                    if let notes = reason.notes ?? reason.description { Text(notes).font(.subheadline) }
                }
            }
            if !reasonMessage.isEmpty { Text(reasonMessage).font(.caption).foregroundStyle(.secondary) }
            PanelPunkCaptionHeader(title: "Variant Covers", icon: "photo.on.rectangle")
            Button("Load variants") { Task { await loadVariants() } }.buttonStyle(.bordered).disabled(busy)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(variants) { variant in
                        VStack(alignment: .leading, spacing: 4) {
                            CoverImage(url: variant.cover).frame(width: 116, height: 174).clipped().clipShape(RoundedRectangle(cornerRadius: 8))
                            Text(variant.variant_name ?? "Variant").font(.caption).lineLimit(2)
                        }.frame(width: 116)
                    }
                }
            }
            if !variantMessage.isEmpty { Text(variantMessage).font(.caption).foregroundStyle(.secondary) }
            if busy { ProgressView() }
        }
    }

    private func loadReasons() async {
        busy = true
        defer { busy = false }
        do {
            reasons = try await PanelPunkVerse.request("issues/\(id)/key-reasons")
            reasonMessage = reasons.isEmpty ? "No key reasons documented." : ""
        } catch { reasonMessage = error.localizedDescription }
    }
    private func loadVariants() async {
        busy = true
        defer { busy = false }
        do {
            variants = try await PanelPunkVerse.request("issues/\(id)/variants")
            variantMessage = variants.isEmpty ? "No variants documented." : ""
        } catch { variantMessage = error.localizedDescription }
    }
}


// Shared editorial copy and explicit paging across Discover and My Library hubs.
enum PanelPunkBrowseCopy {
    static func description(_ title: String) -> String? {
        switch title {
        case "Essentials": "A handpicked starting point for comic readers — landmark stories, influential graphic novels and acclaimed runs worth exploring."
        case "Story Arcs": "Explore major storylines, crossovers and multi-issue events, then discover the comics that tell each story."
        case "Eisner Awards": "Explore acclaimed comics and graphic novels recognized by the Will Eisner Comic Industry Awards."
        case "From Page to Screen": "Discover the comics behind films and television, and explore the stories that inspired their adaptations."
        case "Characters": "Explore heroes, villains and supporting characters, with profiles and associated comics where available."
        case "Teams": "Discover superhero teams, villain groups and other alliances through their appearances and stories."
        case "Creators", "Creator Spotlight", "Today's Creator": "Explore the writers, artists and other creators behind your favorite comics, and discover their published work."
        case "Universes": "Explore fictional continuities and alternate worlds, with connected characters and stories where indexed."
        case "Release Calendar": "Plan your reading around upcoming comic releases, browse release weeks and revisit recently published issues."
        case "My Upcoming Issues": "See upcoming releases that match the series already saved in your library."
        case "New Releases": "Discover the latest published issues and collected editions."
        case "Coming Soon": "Explore upcoming comics and collected editions before they arrive."
        case "Most Anticipated": "Discover upcoming releases ranked by community pull-list activity."
        case "New Series": "Discover upcoming first issues and find a new series to follow."
        case "Key Issues": "Explore significant comic issues, including first appearances, origins and important story developments."
        case "Historical Comics": "Browse historical series and issue dates using the offline Grand Comics Database."
        case "Locations": "Explore fictional cities, worlds and other places that appear in comic stories."
        case "Imprints": "Discover publishing labels and the comics released under them."
        case "Publishers": "Browse comics by the publishers behind them."
        case "Writers": "Find saved comics by the writers who crafted their stories."
        case "Artists": "Find saved comics by the artists who brought their stories to life."
        case "Genres": "Explore your comics by theme and genre."
        case "Decades": "Explore comics from different publication eras."
        case "Collections": "Browse your personal collections and automatically grouped series."
        case "All Comics": "Browse, filter and sort every comic saved in your library."
        case "Reading": "Pick up where you left off and explore the comics you are currently reading."
        case "Completed": "Revisit the comics you have finished reading."
        case "My Favorites": "Revisit the comics you have marked as favorites."
        default: nil
        }
    }
}

struct PanelPunkBrowsePagination: View {
    @Binding var page: Int
    let lastPage: Int?
    let hasMore: Bool
    let loading: Bool

    var body: some View {
        HStack(spacing: 8) {
            Button { page = max(1, page - 1) } label: {
                Image(systemName: "chevron.left").frame(minWidth: 30, minHeight: 32)
            }.disabled(loading || page <= 1).accessibilityLabel("Previous page")
            Spacer(minLength: 0)
            Text(lastPage.map { "Page \(page) of \(max(1, $0))" } ?? "Page \(page)")
                .font(.caption.weight(.semibold)).monospacedDigit().multilineTextAlignment(.center)
            Spacer(minLength: 0)
            Button { page += 1 } label: {
                Image(systemName: "chevron.right").frame(minWidth: 30, minHeight: 32)
            }.disabled(loading || !hasMore).accessibilityLabel("Next page")
        }
        .buttonStyle(.bordered).tint(.red)
        .padding(6).background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
    }
}


struct PanelPunkVersePopularityTest: View {
    struct Record: Codable, Identifiable {
        enum CodingKeys: String, CodingKey { case id, name, average_rating, review_count, reviews_count, rated_issues_count, cover_url, images, start_year, publisher_name }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            func number(_ key: CodingKeys) -> Double? {
                if let value = try? c.decode(Double.self, forKey: key) { return value }
                if let value = try? c.decode(String.self, forKey: key) { return Double(value) }
                return nil
            }
            func integer(_ key: CodingKeys) -> Int? {
                if let value = try? c.decode(Int.self, forKey: key) { return value }
                if let value = try? c.decode(String.self, forKey: key) { return Int(value) }
                return nil
            }
            guard let identifier = integer(.id) else { throw DecodingError.dataCorruptedError(forKey: .id, in: c, debugDescription: "Missing numeric series ID") }
            id = identifier
            name = try? c.decode(String.self, forKey: .name)
            start_year = integer(.start_year)
            publisher_name = try? c.decode(String.self, forKey: .publisher_name)
            average_rating = number(.average_rating)
            review_count = integer(.review_count)
            reviews_count = integer(.reviews_count)
            rated_issues_count = integer(.rated_issues_count)
            cover_url = try? c.decode(String.self, forKey: .cover_url)
            images = try? c.decode(PanelPunkVerse.Images.self, forKey: .images)
        }
        let id: Int
        let name: String?
        let start_year: Int?
        let publisher_name: String?
        let average_rating: Double?
        let review_count: Int?
        let reviews_count: Int?
        let rated_issues_count: Int?
        let cover_url: String?
        let images: PanelPunkVerse.Images?
        var reviews: Int? { review_count ?? reviews_count }
        var cover: URL? { images?.url ?? cover_url.flatMap(URL.init(string:)) }
    }
    @State private var records: [Record] = []
    @State private var report = ""
    @State private var busy = false

    var body: some View {
        List {
            Section {
                Button("Run catalog test") { Task { await run() } }.disabled(busy)
                if busy { ProgressView("Sampling VerseDB…") }
                Text("Samples up to 100 released English-language comic series sorted by average rating. This is a diagnostic, not a verified trending chart.")
                    .font(.caption).foregroundStyle(.secondary)
                if !report.isEmpty {
                    Text(report).font(.footnote).textSelection(.enabled)
                    ShareLink(item: report)
                }
            }
            Section("Most reviewed in sample") {
                ForEach(records.prefix(25)) { record in
                    HStack {
                        if let cover = record.cover {
                            CoverImage(url: cover).frame(width: 44, height: 66).clipped()
                        }
                        VStack(alignment: .leading) {
                            Text(record.name ?? "Unnamed series")
                            Text("Reviews: \(record.reviews.map(String.init) ?? "Unavailable")")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }.navigationTitle("Test Popular Catalog")
    }

    private func run() async {
        busy = true
        records = []
        report = ""
        defer { busy = false }
        let start = Date()
        do {
            var sample: [Record] = []
            var seen = Set<Int>()
            var total: Int?
            for page in 1...2 {
                let response: PanelPunkVerse.Envelope<[Record]> = try await PanelPunkVerse.envelope("series", query: [
                    .init(name: "medium", value: "comic"),
                    .init(name: "languages", value: "en"),
                    .init(name: "hide_unreleased", value: "true"),
                    .init(name: "sort", value: "average_rating"),
                    .init(name: "direction", value: "desc"),
                    .init(name: "limit", value: "50"),
                    .init(name: "page", value: String(page))
                ], fresh: true)
                total = response.meta?.total ?? total
                sample += response.data.filter { seen.insert($0.id).inserted }
                if response.data.isEmpty || (response.meta?.last_page ?? 2) <= page { break }
            }
            let counts = sample.compactMap(\.reviews)
            let rated = sample.filter { ($0.average_rating ?? 0) > 0 }.count
            let reviewed = counts.filter { $0 > 0 }.count
            let average = counts.isEmpty ? 0 : Double(counts.reduce(0, +)) / Double(counts.count)
            records = sample.filter { ($0.reviews ?? 0) > 0 }.sorted {
                if $0.reviews != $1.reviews { return ($0.reviews ?? 0) > ($1.reviews ?? 0) }
                return ($0.average_rating ?? 0) > ($1.average_rating ?? 0)
            }
            let percent = sample.isEmpty ? 0 : 100.0 * Double(rated) / Double(sample.count)
            let reviewPercent = sample.isEmpty ? 0 : 100.0 * Double(reviewed) / Double(sample.count)
            report = [
                "Connection successful",
                "Eligible total: \(total.map(String.init) ?? "Unavailable")",
                "Sampled: \(sample.count)",
                "Rated: \(rated) (\(String(format: "%.1f", percent))%)",
                "With reviews: \(reviewed) (\(String(format: "%.1f", reviewPercent))%)",
                "Review count field present: \(counts.count)/\(sample.count)",
                "Average reviews (known counts): \(counts.isEmpty ? "Unavailable" : String(format: "%.2f", average))",
                "Maximum reviews: \(counts.max().map(String.init) ?? "Unavailable")",
                "Elapsed: \(String(format: "%.2f", Date().timeIntervalSince(start)))s",
                "Top reviewed series in sample:",
                records.prefix(25).map { "\($0.name ?? "Unnamed") — \($0.reviews ?? 0)" }.joined(separator: "\n")
            ].joined(separator: "\n")
        } catch {
            report = "VerseDB series catalog test failed: \(String(reflecting: error))"
        }
    }
}
