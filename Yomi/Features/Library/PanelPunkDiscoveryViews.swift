import SwiftUI

struct PanelPunkExternalDetail: View {
    let comic: PanelPunkExternalComic
    @State private var enriched: PanelPunkExternalComic?
    @State private var metadataError: String?

    private var displayed: PanelPunkExternalComic { enriched ?? comic }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                CoverImage(url: displayed.cover ?? comic.cover)
                    .frame(width: 142, height: 213).clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                Text(displayed.displayTitle).font(.largeTitle.bold())
                if let year = displayed.year { Text(String(year)).font(.headline) }
                if let date = displayed.date { Text(date).font(.subheadline) }
                if let publisher = displayed.publisher { Text(publisher).font(.headline) }
                if let count = displayed.issueCount { Text("\(count) issues").font(.subheadline) }
                if !displayed.credits.isEmpty { Text(displayed.credits.joined(separator: " · ")).font(.subheadline) }
                if !displayed.genres.isEmpty { Text(displayed.genres.joined(separator: " · ")).font(.footnote) }
                Text("Metadata · \(displayed.provider)").font(.caption).foregroundStyle(.secondary)
                if comic.id.hasPrefix("essential:"), displayed.id != comic.id {
                    Text("Curated selection").font(.caption).foregroundStyle(.secondary)
                }
                if !displayed.sources.isEmpty {
                    Text(displayed.sources.map { SourceStatus.sourceName($0.sourceId) }
                        .uniquedSourceNames().joined(separator: " · ")).font(.subheadline)
                }
                NavigationLink {
                    PanelPunkReadingSources(comic: displayed)
                } label: {
                    Label("Find Reading Source", systemImage: "magnifyingglass")
                }.buttonStyle(.borderedProminent).tint(.red)
                if let summary = displayed.summary, !summary.isEmpty {
                    PanelPunkCaptionHeader(title: "Synopsis", icon: "text.bubble")
                    PanelPunkSynopsis(summary)
                }
                if let metadataError {
                    Text(metadataError).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(YomiTokens.Layout.screenMargin)
            .frame(maxWidth: 650, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(displayed.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: comic.id) {
            do {
                if comic.id.hasPrefix("essential:"),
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

    var body: some View {
        List {
            ForEach(matches) { manga in
                NavigationLink { MangaDetailView(manga: manga) } label: {
                    HStack(spacing: 12) {
                        CoverImage(url: manga.coverURL).frame(width: 44, height: 66).clipped()
                        VStack(alignment: .leading) {
                            Text(manga.title)
                            Text(SourceStatus.sourceName(manga.sourceId)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if loading { ProgressView("Searching enabled sources…") }
            if !loading, matches.isEmpty {
                ContentUnavailableView("No matching sources", systemImage: "books.vertical", description: Text(error ?? "No compatible titles were returned."))
            }
            if !loading {
                NavigationLink("Search sources by title") { GlobalSearchView(initialQuery: comic.searchTitle) }
                Button("Retry") { attempt += 1 }
            }
        }
        .navigationTitle("Reading Sources")
        .task(id: attempt) {
            loading = true
            defer { loading = false }
            error = nil
            do { matches = try await PanelPunkDiscovery.sourceMatches(comic) }
            catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}

struct PanelPunkDiscoveryPoster: View {
    let comic: PanelPunkExternalComic
    let width: CGFloat
    @State private var fallbackCover: URL?

    var body: some View {
        NavigationLink {
            if comic.id.hasPrefix("library:"), let manga = comic.sources.first {
                MangaDetailView(manga: manga)
            } else {
                PanelPunkExternalDetail(comic: comic)
            }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                if let cover = comic.cover ?? fallbackCover {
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
                Text(comic.displayTitle).font(.caption.weight(.medium)).lineLimit(2)
                if let date = comic.date {
                    Text(date).font(.caption2).foregroundStyle(.secondary)
                } else if let year = comic.year {
                    Text(String(year)).font(.caption2).foregroundStyle(.secondary)
                }
            }.frame(width: width, alignment: .leading)
        }
        .buttonStyle(.plain)
        .modifier(ExternalPosterActions(comic: comic))
        .task(id: comic.id) {
            guard comic.cover == nil, comic.id.hasPrefix("metron:series:"), fallbackCover == nil else { return }
            if let detail = try? await PanelPunkDiscovery.detail(comic), !Task.isCancelled {
                fallbackCover = detail.cover
            }
        }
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
            PanelPunkVerticalShelfLabel(title: title, icon: icon, height: width * 1.5 + 36)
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
                if comics.isEmpty && arcs.isEmpty && creator == nil {
                    if loaded {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(error ?? "No comics available").font(.footnote).foregroundStyle(.secondary)
                            Button("Retry") { attempt += 1 }.buttonStyle(.borderless)
                        }.frame(width: max(width, 180), alignment: .leading)
                    } else { ProgressView().padding() }
                }
            }
        }
        .task(id: LoadKey(attempt: attempt, day: day)) { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            if title == "Creator Spotlight" { day = Calendar.current.startOfDay(for: Date()) }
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
                Text(entity.name).font(.caption.bold()).lineLimit(2)
                Text(subtitle).font(.caption2).foregroundStyle(.secondary)
            }.frame(width: width, alignment: .leading)
        }.buttonStyle(.plain)
    }

    private func load() async {
        do {
            let fresh = attempt > 0
            switch title {
            case "New Releases": comics = try await PanelPunkDiscovery.releases(fresh: fresh)
            case "Popular": comics = Array(try await PanelPunkDiscovery.popular(fresh: fresh).prefix(30))
            case "Essentials":
                comics = PanelPunkDiscovery.essentials
                for index in comics.indices.prefix(5) {
                    let seed = comics[index]
                    guard let match = try? await PanelPunkDiscovery.searchSeries(seed.title, year: seed.year),
                          let detail = try? await PanelPunkDiscovery.detail(match), !Task.isCancelled else { continue }
                    comics[index].cover = detail.cover
                    comics[index].summary = detail.summary
                }
            case "Story Arcs":
                let names = ["Crisis on Infinite Earths", "Civil War", "Knightfall", "The Infinity Gauntlet", "The Dark Phoenix Saga"]
                for name in names {
                    let results = try await PanelPunkDiscovery.entities(.arcs, search: name, fresh: fresh)
                    guard !Task.isCancelled else { return }
                    if let entity = results.first(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }),
                       !arcs.contains(where: { $0.id == entity.id }) { arcs.append(entity) }
                }
            default:
                let featured = try await PanelPunkDiscovery.spotlight(on: day, fresh: fresh)
                creator = featured.entity
                creatorRole = featured.role
                comics = Array(featured.comics.prefix(16))
            }
            error = nil
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
        loaded = !Task.isCancelled
    }
}

struct PanelPunkDirectoryView: View {
    let directory: PanelPunkDiscovery.Directory
    @State private var entities: [PanelPunkDiscovery.Entity] = []
    @State private var query = ""
    @State private var loading = true
    @State private var error: String?
    @State private var page = 1
    @State private var hasMore = false
    @State private var attempt = 0

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 145), spacing: 12)], spacing: 12) {
                ForEach(entities) { entity in
                    NavigationLink {
                        PanelPunkEntityComics(directory: directory, entity: entity)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            if let raw = entity.image, let url = URL(string: raw) {
                                CoverImage(url: url).frame(height: 100).clipped()
                            }
                            Text(entity.name).font(.subheadline.bold()).lineLimit(2)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
                        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10))
                    }.buttonStyle(.plain)
                }
            }
            if loading { ProgressView().padding() }
            if !loading, entities.isEmpty {
                ContentUnavailableView("No results", systemImage: "magnifyingglass", description: Text(error ?? "Try another name."))
            }
            if !loading, error != nil { Button("Retry") { attempt += 1 }.padding() }
            if !loading, hasMore { Button("Load More") { page += 1 }.padding() }
        }
        .padding(.horizontal, YomiTokens.Layout.screenMargin)
        .navigationTitle(directory.rawValue)
        .searchable(text: $query)
        .onChange(of: query) { _, _ in page = 1 }
        .task(id: Request(query: query, page: page, attempt: attempt)) {
            let currentPage = page
            let term = query
            if currentPage == 1 { entities = []; hasMore = false }
            loading = true
            defer { if !Task.isCancelled { loading = false } }
            do {
                if currentPage == 1 { try await Task.sleep(for: .milliseconds(300)) }
                let results = try await PanelPunkDiscovery.entities(directory, search: term, page: currentPage)
                try Task.checkCancellation()
                var seen = Set(entities.map(\.id))
                let next = results.filter { seen.insert($0.id).inserted }
                entities += next
                hasMore = !next.isEmpty
                error = nil
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private struct Request: Hashable { let query: String; let page: Int; let attempt: Int }
}

struct PanelPunkEntityComics: View {
    let directory: PanelPunkDiscovery.Directory
    let entity: PanelPunkDiscovery.Entity
    @State private var comics: [PanelPunkExternalComic] = []
    @State private var page = 1
    @State private var loading = true
    @State private var hasMore = false
    @State private var error: String?
    @State private var attempt = 0

    var body: some View {
        ScrollView {
            if let desc = entity.desc { PanelPunkSynopsis(desc).padding(.vertical) }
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
                Text("Comic Vine issue listings").font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 12)], alignment: .leading, spacing: 16) {
                ForEach(comics) { comic in PanelPunkDiscoveryPoster(comic: comic, width: 126) }
            }
            if loading { ProgressView().padding() }
            if !loading, comics.isEmpty {
                ContentUnavailableView("No comics available", systemImage: "books.vertical", description: error.map { Text($0) })
            }
            if !loading, error != nil { Button("Retry") { attempt += 1 }.padding() }
            if !loading, hasMore { Button("Load More") { page += 1 }.padding() }
        }
        .padding(.horizontal, YomiTokens.Layout.screenMargin)
        .navigationTitle(entity.name)
        .task(id: "\(page):\(attempt)") {
            loading = true
            defer { if !Task.isCancelled { loading = false } }
            do {
                let results = try await PanelPunkDiscovery.bibliography(directory, entity: entity, page: page)
                try Task.checkCancellation()
                let merged = PanelPunkDiscovery.unique(comics + results)
                hasMore = merged.count > comics.count
                comics = merged
                error = nil
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}

struct PanelPunkRelatedShelf: View {
    let comics: [PanelPunkExternalComic]
    let size: Int
    private var width: CGFloat { PanelPunkShelfSize.width(size, base: 120) }

    var body: some View {
        Group {
            if !comics.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        PanelPunkCaptionHeader(title: "You May Also Like", icon: "sparkles")
                        ScrollView(.horizontal) {
                            LazyHStack(alignment: .top, spacing: 12) {
                                ForEach(comics) { comic in PanelPunkDiscoveryPoster(comic: comic, width: width) }
                            }
                        }
                        .scrollIndicators(.hidden)
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }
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
        default: "seal"
        }
    }

    private var color: Color {
        switch directory {
        case .characters: Color(red: 0.37, green: 0.28, blue: 0.58)
        case .teams: Color(red: 0.22, green: 0.43, blue: 0.48)
        case .locations: Color(red: 0.26, green: 0.42, blue: 0.28)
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
        .task(id: directory) {
            guard covers.isEmpty, let entity = try? await PanelPunkDiscovery.entities(directory).first,
                  let comics = try? await PanelPunkDiscovery.bibliography(directory, entity: entity) else { return }
            for comic in comics.prefix(3) {
                if Task.isCancelled { return }
                if let url = comic.cover {
                    covers.append(url)
                } else if let detail = try? await PanelPunkDiscovery.detail(comic), let url = detail.cover {
                    covers.append(url)
                }
            }
        }
    }
}
