import SwiftUI

struct PanelPunkExternalDetail: View {
    let comic: PanelPunkExternalComic
    @State private var enriched: PanelPunkExternalComic?
    @State private var metadataError: String?
    @State private var streamPunkUnavailable = false
    @Environment(\.openURL) private var openURL

    private var displayed: PanelPunkExternalComic { enriched ?? comic }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                detailHeader
                if let adaptations = comic.screenAdaptations, !adaptations.isEmpty {
                    PanelPunkCaptionHeader(title: "Screen Adaptations", icon: "film")
                    ForEach(adaptations, id: \.self) { adaptation in
                        VStack(alignment: .leading, spacing: 6) {
                            if let source = adaptation.sourceURL {
                                Link(adaptation.caption, destination: source)
                            } else {
                                Text(adaptation.caption)
                            }
                            if let url = adaptation.streamPunkURL {
                                Button {
                                    openURL(url) { accepted in
                                        if !accepted { streamPunkUnavailable = true }
                                    }
                                } label: {
                                    Label {
                                        Text("Open in StreamPunk")
                                    } icon: {
                                        Image("StreamPunkLogo").resizable().scaledToFit()
                                            .frame(width: 22, height: 22)
                                            .clipShape(RoundedRectangle(cornerRadius: 4))
                                            .accessibilityHidden(true)
                                    }
                                }.buttonStyle(.bordered)
                            }
                        }
                    }
                }
                if let awards = comic.eisnerAwards, !awards.isEmpty {
                    PanelPunkCaptionHeader(title: "Eisner Awards", icon: "trophy")
                    ForEach(awards, id: \.self) { award in
                        if let source = award.sourceURL {
                            Link(award.caption, destination: source)
                        } else {
                            Text(award.caption)
                        }
                    }
                }
                if let summary = displayed.summary, !summary.isEmpty {
                    PanelPunkCaptionHeader(title: "Synopsis", icon: "text.bubble")
                    PanelPunkSynopsis(summary)
                }
                if let metadataError {
                    Text(metadataError).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(YomiTokens.Layout.screenMargin)
            .frame(maxWidth: 840, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(displayed.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .alert("StreamPunk could not open", isPresented: $streamPunkUnavailable) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Install a StreamPunk build that supports opening movie and TV detail links.")
        }
        .task(id: comic.id) {
            do {
                if (comic.id.hasPrefix("essential:") || comic.id.hasPrefix("adaptation:") || comic.id.hasPrefix("eisner:")),
                   let match = try await PanelPunkDiscovery.searchSeries(comic.title, year: comic.year) {
                    enriched = match
                    enriched = try await PanelPunkDiscovery.detail(match)
                } else {
                    enriched = try await PanelPunkDiscovery.detail(comic)
                }
            } catch {
                if !Task.isCancelled { metadataError = error.localizedDescription }
            }
        }
    }
    @AppStorage("ppDetailCoverSize") private var coverSize = 1
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.yomiCanvas) private var canvas

    private var coverWidth: CGFloat {
        PanelPunkShelfSize.width(coverSize, base: sizeClass == .compact ? 100 : 154)
    }

    private var detailHeader: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 18) {
                detailCover
                detailMetadata.frame(minWidth: 230, maxWidth: .infinity, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 14) {
                detailCover
                detailMetadata
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(canvas.surface1, in: RoundedRectangle(cornerRadius: 16))
    }

    private var detailCover: some View {
        CoverImage(url: displayed.cover ?? comic.cover)
            .frame(width: coverWidth, height: coverWidth * 1.5)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var detailMetadata: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(displayed.displayTitle).font(.title.bold())
            if let date = displayed.date {
                Label(date, systemImage: "calendar").font(.subheadline)
            } else if let year = displayed.year {
                Text(String(year)).font(.subheadline)
            }
            if let publisher = displayed.publisher { Text(publisher).font(.headline) }
            if let count = displayed.issueCount { Text("\(count) issues").font(.subheadline) }
            if !displayed.credits.isEmpty { Text(displayed.credits.joined(separator: " · ")).font(.subheadline) }
            if !displayed.genres.isEmpty {
                Text(displayed.genres.joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary)
            }
            Text("Metadata · \(displayed.provider)").font(.caption).foregroundStyle(.secondary)
            if !displayed.sources.isEmpty {
                Text(displayed.sources.map { SourceStatus.sourceName($0.sourceId) }
                    .uniquedSourceNames().joined(separator: " · ")).font(.caption)
            }
            NavigationLink {
                PanelPunkReadingSources(comic: displayed)
            } label: {
                Label("Find Reading Source", systemImage: "magnifyingglass")
            }.buttonStyle(.borderedProminent).tint(.red)
        }.fixedSize(horizontal: false, vertical: true)
    }

}

private extension Array where Element == String {
    func uniquedSourceNames() -> [String] { Array(Set(self)).sorted() }
}

private struct PanelPunkReadingSources: View {
    let comic: PanelPunkExternalComic
    @State private var matches: [Manga] = []
    @State private var loading = true
    @State private var error: String?
    @State private var attempt = 0
    @Environment(\.yomiCanvas) private var canvas

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if !matches.isEmpty {
                    PanelPunkCaptionHeader(title: "Matching Sources", icon: "books.vertical")
                    ForEach(matches) { manga in sourceRow(manga) }
                }
                if loading {
                    ProgressView("Searching enabled sources…").font(.subheadline)
                } else {
                    if matches.isEmpty {
                        ContentUnavailableView("No matching sources", systemImage: "books.vertical",
                                               description: Text(error ?? "No enabled source returned a matching title."))
                    }
                    HStack {
                        NavigationLink { GlobalSearchView(initialQuery: comic.searchTitle) } label: {
                            Label("Search by Title", systemImage: "magnifyingglass")
                        }
                        Button("Retry", systemImage: "arrow.clockwise") { attempt += 1 }
                    }.buttonStyle(.bordered)
                }
            }
            .padding(YomiTokens.Layout.screenMargin)
            .frame(maxWidth: 700)
            .frame(maxWidth: .infinity)
        }
        .background(canvas.bg.ignoresSafeArea())
        .navigationTitle("Reading Sources")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: attempt) {
            loading = true
            defer { if !Task.isCancelled { loading = false } }
            error = nil
            do {
                let found = try await PanelPunkDiscovery.sourceMatches(comic) { results in
                    if !Task.isCancelled { matches = results }
                }
                if !Task.isCancelled { matches = found }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            CoverImage(url: comic.cover)
                .frame(width: 56, height: 84).clipped()
                .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 5) {
                Text(comic.displayTitle).font(.headline)
                if let publisher = comic.publisher { Text(publisher).font(.subheadline).foregroundStyle(.secondary) }
                if let date = comic.date { Text(date).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(canvas.surface1, in: RoundedRectangle(cornerRadius: 12))
    }

    private func sourceRow(_ manga: Manga) -> some View {
        NavigationLink { MangaDetailView(manga: manga) } label: {
            HStack(spacing: 12) {
                CoverImage(url: manga.coverURL).frame(width: 44, height: 66).clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                VStack(alignment: .leading, spacing: 4) {
                    Text(SourceStatus.sourceName(manga.sourceId)).font(.headline)
                    Text(manga.title).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }
            .padding(12)
            .background(canvas.surface1, in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

struct PanelPunkDiscoveryPoster: View {
    let comic: PanelPunkExternalComic
    let width: CGFloat

    private var metadata: String? {
        if let date = comic.date { return date }
        if let award = comic.eisnerAwards?.first { return award.caption }
        if let adaptation = comic.screenAdaptations?.first { return adaptation.caption }
        return comic.year.map { String($0) }
    }

    var body: some View {
        NavigationLink {
            if comic.id.hasPrefix("library:"), let manga = comic.sources.first {
                MangaDetailView(manga: manga)
            } else {
                PanelPunkExternalDetail(comic: comic)
            }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                if let cover = comic.cover {
                    CoverImage(url: cover)
                        .frame(width: width, height: width * 1.5).clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                } else {
                    RoundedRectangle(cornerRadius: 8).fill(.quaternary)
                        .frame(width: width, height: width * 1.5)
                        .overlay(alignment: .bottomLeading) {
                            Text(comic.title).font(.headline.bold()).lineLimit(4).padding(8)
                        }
                }
                PanelPunkPosterCaption(title: comic.displayTitle, metadata: metadata)
            }.frame(width: width, alignment: .leading)
        }
        .buttonStyle(.plain)
        .modifier(ExternalPosterActions(comic: comic))

    }
}

/// The same two caption lines are reserved at each Dynamic Type size.
struct PanelPunkPosterCaption: View {
    let title: String
    var metadata: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let metadata {
                Text(title).fontWeight(.medium).lineLimit(1, reservesSpace: true)
                Text(metadata).foregroundStyle(.secondary).lineLimit(1, reservesSpace: true)
            } else {
                Text(title).fontWeight(.medium).lineLimit(2, reservesSpace: true)
            }
        }.font(.caption)
    }
}

private struct ExternalPosterActions: ViewModifier {
    let comic: PanelPunkExternalComic
    func body(content: Content) -> some View {
        if let manga = comic.sources.first, comic.sources.count == 1 {
            content.modifier(PanelPunkComicMenu(manga: manga))
        } else {
            content.contextMenu {
                NavigationLink { PanelPunkExternalDetail(comic: comic) } label: {
                    Label("View Details", systemImage: "info.circle")
                }
                NavigationLink { PanelPunkReadingSources(comic: comic) } label: {
                    Label("Find Reading Source", systemImage: "magnifyingglass")
                }
            }
        }
    }
}

struct PanelPunkExternalShelf: View {
    let title: String
    let size: Int
    @State private var comics: [PanelPunkExternalComic] = []
    @State private var arcs: [PanelPunkDiscovery.Entity] = []
    @State private var creator: PanelPunkDiscovery.Entity?
    @State private var creatorRole = ""
    @State private var error: String?
    @State private var loaded = false
    @State private var slow = false
    @State private var canRetry = false
    @State private var attempt = 0
    @State private var day = Calendar.current.startOfDay(for: Date())
    private var width: CGFloat { PanelPunkShelfSize.width(size, base: 135) }
    private var icon: String {
        switch title {
        case "New Releases": "calendar"
        case "Popular": "chart.bar"
        case "Essentials": "star"
        case "Story Arcs": "point.3.connected.trianglepath.dotted"
        default: "person.crop.circle"
        }
    }

    var body: some View {
        PanelPunkShelf {
            if title == "New Releases", !comics.isEmpty {
                NavigationLink { PanelPunkReleaseCatalog(comics: comics, needsRefresh: !loaded) } label: {
                    PanelPunkVerticalShelfLabel(title: title, icon: icon, height: width * 1.5)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Browse New Releases")
            } else {
                PanelPunkVerticalShelfLabel(title: title, icon: icon, height: width * 1.5)
            }
        } content: {
            LazyHStack(alignment: .top, spacing: 12) {
                if let creator {
                    entityTile(creator, directory: .creators, subtitle: creatorRole)
                }
                ForEach(arcs) { entity in
                    entityTile(entity, directory: .arcs, subtitle: "Story arc")
                }
                ForEach(comics) { comic in
                    PanelPunkDiscoveryPoster(comic: comic, width: width)
                }
                if title == "New Releases", !comics.isEmpty {
                    NavigationLink { PanelPunkReleaseCatalog(comics: comics, needsRefresh: !loaded) } label: {
                        VStack(spacing: 8) {
                            Image(systemName: "arrow.right.circle").font(.title2)
                            Text("Browse All").font(.caption.bold())
                        }
                        .frame(width: width * 0.75, height: width * 1.5)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                    }.buttonStyle(.plain)
                }
                if comics.isEmpty && arcs.isEmpty && creator == nil {
                    if loaded {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(error ?? "No comics available").font(.footnote).foregroundStyle(.secondary)
                            Button("Retry") { attempt += 1 }.buttonStyle(.borderless)
                        }.frame(width: max(width, 180), alignment: .leading)
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            if !canRetry { ProgressView(slow ? "Waiting for the provider…" : "Loading…") }
                            if canRetry {
                                Text("The provider is taking longer than expected.").font(.footnote).foregroundStyle(.secondary)
                                Button("Retry") { attempt += 1 }.buttonStyle(.borderless)
                            }
                        }.frame(width: max(width, 180), alignment: .leading)
                    }
                }
            }
        }
        .task(id: LoadKey(attempt: attempt, day: day)) { await load() }
        .task(id: LoadKey(attempt: attempt, day: day)) {
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled && !loaded { slow = true }
            try? await Task.sleep(for: .seconds(17))
            if !Task.isCancelled && !loaded { canRetry = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            if title == "Creator Spotlight" || title == "New Releases" { day = Calendar.current.startOfDay(for: Date()) }
        }
    }

    private struct LoadKey: Hashable { let attempt: Int; let day: Date }

    private func entityTile(_ entity: PanelPunkDiscovery.Entity, directory: PanelPunkDiscovery.Directory, subtitle: String) -> some View {
        NavigationLink { PanelPunkEntityComics(directory: directory, entity: entity) } label: {
            VStack(alignment: .leading, spacing: 5) {
                if let image = entity.image, let url = URL(string: image) {
                    CoverImage(url: url).frame(width: width, height: width * 1.5).clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                } else {
                    RoundedRectangle(cornerRadius: 8).fill(.quaternary)
                        .frame(width: width, height: width * 1.5)
                        .overlay { Image(systemName: icon).font(.largeTitle) }
                }
                PanelPunkPosterCaption(title: entity.name, metadata: directory == .arcs ? nil : subtitle)
            }.frame(width: width, alignment: .leading)
        }.buttonStyle(.plain)
    }

    private func load() async {
        loaded = false
        slow = false
        canRetry = false
        do {
            let fresh = attempt > 0
            switch title {
            case "New Releases":
                comics = try await PanelPunkDiscovery.releases(fresh: fresh) { results in
                    comics = results
                }
            case "Popular":
                comics = Array(try await PanelPunkDiscovery.popular(fresh: fresh) { results in
                    comics = Array(results.prefix(30))
                }.prefix(30))
            case "Essentials":
                comics = PanelPunkDiscovery.essentials
            case "Story Arcs":
                arcs = try await PanelPunkDiscovery.featuredArcs(fresh: fresh)
            default:
                let featured = try await PanelPunkDiscovery.spotlight(on: day, fresh: fresh) { entity, role, results in
                    creator = entity
                    creatorRole = role
                    comics = Array(results.prefix(16))
                }
                creator = featured.entity
                creatorRole = featured.role
                comics = Array(featured.comics.prefix(16))
            }
            try Task.checkCancellation()
            error = nil
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
        if !Task.isCancelled { loaded = true }
    }
}

struct PanelPunkDirectoryView: View {
    let directory: PanelPunkDiscovery.Directory
    @State private var entities: [PanelPunkDiscovery.Entity] = []
    @State private var entity: PanelPunkDiscovery.Entity?
    @State private var query = ""
    @State private var loading = true
    @State private var error: String?
    @State private var page = 1
    @State private var hasMore = false
    @State private var attempt = 0

    var body: some View {
        PanelPunkEntityComics(directory: directory, entity: entity, extraFilters: AnyView(directoryFilters))
            .id(entity?.id)
            .onChange(of: query) { _, _ in page = 1 }
            .task(id: Request(query: query, page: page, attempt: attempt)) { await loadEntities() }
    }

    private var directoryFilters: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Search " + directory.rawValue.lowercased(), text: $query)
                .textFieldStyle(.roundedBorder)
            if !entities.isEmpty {
                Picker(directory.rawValue, selection: Binding<Int?>(get: { entity?.id }, set: { id in
                    entity = entities.first { $0.id == id }
                })) {
                    Text("Choose a name").tag(nil as Int?)
                    if let entity, !entities.contains(where: { $0.id == entity.id }) {
                        Text(entity.name).tag(Optional(entity.id))
                    }
                    ForEach(entities) { entry in Text(entry.name).tag(Optional(entry.id)) }
                }.pickerStyle(.menu).tint(.primary)
            }
            if loading { ProgressView() }
            if !loading, entities.isEmpty, error == nil { Text("No names found").font(.caption) }
            if let error {
                Text(error).font(.caption)
                Button("Retry") { attempt += 1 }
            }
            if !loading, hasMore { Button("More names") { page += 1 } }
        }
    }

    private func loadEntities() async {
        let currentPage = page
        let term = query
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        do {
            if currentPage == 1 { try await Task.sleep(for: .milliseconds(300)) }
            let showsFeaturedArcs = directory == .arcs && term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let results = if showsFeaturedArcs {
                try await PanelPunkDiscovery.featuredArcs(fresh: attempt > 0)
            } else {
                try await PanelPunkDiscovery.entities(directory, search: term, page: currentPage)
            }
            try Task.checkCancellation()
            if currentPage == 1 { entities = [] }
            var seen = Set(entities.map(\.id))
            let next = results.filter { seen.insert($0.id).inserted }
            entities += next
            hasMore = !showsFeaturedArcs && !next.isEmpty
            error = nil
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private struct Request: Hashable { let query: String; let page: Int; let attempt: Int }
}

struct PanelPunkEntityComics: View {
    let directory: PanelPunkDiscovery.Directory
    let entity: PanelPunkDiscovery.Entity?
    var extraFilters: AnyView? = nil
    @State private var comics: [PanelPunkExternalComic] = []
    @State private var page = 1
    @State private var loading = true
    @State private var hasMore = false
    @State private var error: String?
    @State private var attempt = 0

    var body: some View {
        PanelPunkCollectionTitles(
            name: entity?.name ?? directory.rawValue, titles: [], external: comics,
            extraFilters: extraFilters, resultsHeader: AnyView(resultsHeader), resultsFooter: AnyView(resultsFooter)
        )
        .task(id: "\(page):\(attempt)") {
            guard let entity else { return }
            loading = true
            defer { if !Task.isCancelled { loading = false } }
            do {
                let results = try await PanelPunkDiscovery.bibliography(directory, entity: entity, page: page)
                try Task.checkCancellation()
                let merged = PanelPunkDiscovery.unique(comics + results)
                hasMore = merged.count > comics.count
                comics = merged
                error = nil
                loading = false
                if merged.contains(where: { $0.cover == nil }),
                   let artwork = try? await PanelPunkDiscovery.bibliographyCovers(directory, entity: entity, page: page),
                   !Task.isCancelled {
                    comics = comics.map { result in
                        var comic = result
                        comic.cover = comic.cover ?? artwork[comic.id]
                        return comic
                    }
                }
                try Task.checkCancellation()
                let covers = comics.compactMap(\.cover).prefix(3).map(\.absoluteString)
                if !covers.isEmpty { UserDefaults.standard.set(covers, forKey: directory.coverCacheKey) }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    @ViewBuilder private var resultsHeader: some View {
        if let desc = entity?.desc { PanelPunkSynopsis(desc).padding(.vertical) }
        if directory == .arcs, !comics.isEmpty {
            Text("Related series").font(.headline).frame(maxWidth: .infinity, alignment: .leading)
            let series = PanelPunkDiscovery.unique(comics.compactMap { issue -> PanelPunkExternalComic? in
                guard let id = issue.seriesID else { return nil }
                return PanelPunkExternalComic(id: id, title: issue.searchTitle, cover: issue.cover)
            })
            ForEach(series) { comic in
                NavigationLink(comic.title) { PanelPunkExternalDetail(comic: comic) }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Text("Issues").font(.headline).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
        }
    }

    @ViewBuilder private var resultsFooter: some View {
        if entity == nil {
            Text("Choose a name in Filters to see comics.").font(.footnote).foregroundStyle(.secondary)
        } else if loading {
            ProgressView().padding()
        } else {
            if comics.isEmpty {
                ContentUnavailableView("No comics available", systemImage: "books.vertical", description: error.map { Text($0) })
            }
            if error != nil { Button("Retry") { attempt += 1 }.padding() }
            if hasMore { Button("Load More") { page += 1 }.padding() }
        }
    }
}

struct PanelPunkRelatedShelf: View {
    let comics: [PanelPunkExternalComic]
    let size: Int
    let loading: Bool
    let retry: () -> Void
    private var width: CGFloat { PanelPunkShelfSize.width(size, base: 120) }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                PanelPunkCaptionHeader(title: "You May Also Like", icon: "sparkles")
                if !comics.isEmpty {
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            ForEach(comics) { comic in PanelPunkDiscoveryPoster(comic: comic, width: width) }
                        }
                    }
                    .scrollIndicators(.hidden)
                } else if loading {
                    ProgressView("Finding related titles…").font(.footnote)
                } else {
                    Text("No related titles found yet.").font(.footnote).foregroundStyle(.secondary)
                    Button("Retry", action: retry).buttonStyle(.borderless)
                }
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }
}

struct PanelPunkDirectoryTile: View {
    let directory: PanelPunkDiscovery.Directory
    let size: Int
    @State private var covers: [URL] = []

    private var icon: String {
        switch directory {
        case .characters: "person.crop.circle"
        case .teams: "person.3"
        case .locations: "map"
        case .arcs: "point.3.connected.trianglepath.dotted"
        default: "seal"
        }
    }

    private var color: Color {
        switch directory {
        case .characters: Color(red: 0.37, green: 0.28, blue: 0.58)
        case .teams: Color(red: 0.22, green: 0.43, blue: 0.48)
        case .locations: Color(red: 0.26, green: 0.42, blue: 0.28)
        case .arcs: Color(red: 0.54, green: 0.22, blue: 0.32)
        default: Color(red: 0.56, green: 0.35, blue: 0.24)
        }
    }

    var body: some View {
        NavigationLink { PanelPunkDirectoryView(directory: directory) } label: {
            HStack(spacing: 8) {
                ZStack {
                    if covers.isEmpty { Image(systemName: icon).font(.largeTitle).foregroundStyle(.white.opacity(0.8)) }
                    ForEach(Array(covers.enumerated()), id: \.offset) { entry in
                        CoverImage(url: entry.element)
                            .frame(width: PanelPunkShelfSize.width(size, base: 48), height: PanelPunkShelfSize.width(size, base: 72))
                            .clipped().clipShape(RoundedRectangle(cornerRadius: 4))
                            .rotationEffect(.degrees(Double(entry.offset - 1) * 12))
                            .offset(x: CGFloat(entry.offset - 1) * 12)
                    }
                }.frame(width: PanelPunkShelfSize.width(size, base: 80))
                Text(directory.rawValue).font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.65)
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(width: PanelPunkShelfSize.width(size, base: 205), height: PanelPunkShelfSize.width(size, base: 105))
            .foregroundStyle(.white)
            .background(LinearGradient(colors: [color, color.opacity(0.85), color.opacity(0.65)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .onAppear {
            covers = (UserDefaults.standard.stringArray(forKey: directory.coverCacheKey) ?? [])
                .compactMap(URL.init(string:))
        }
    }
}
