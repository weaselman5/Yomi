import SwiftUI
import UIKit

struct PanelPunkExternalDetail: View {
    let comic: PanelPunkExternalComic
    @State private var enriched: PanelPunkExternalComic?
    @State private var showArtworkInspector = false
    @State private var selectedArtwork: URL?
    @AppStorage("ppArtworkRevision") private var artworkRevision = 0
    @State private var metadataError: String?
    @State private var streamPunkUnavailable = false
    @State private var readingSourceComic: PanelPunkExternalComic?
    @Environment(\.openURL) private var openURL

    init(comic: PanelPunkExternalComic, showReadingSources: Bool = false) {
        self.comic = comic
        _readingSourceComic = State(initialValue: showReadingSources ? comic : nil)
    }

    private var displayed: PanelPunkExternalComic { enriched ?? comic }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                detailHeader
                if let readingSourceComic {
                    PanelPunkReadingSources(comic: readingSourceComic)
                }
                if comic.id.hasPrefix("verse:") { PanelPunkVerseCredit() }
                if comic.id.hasPrefix("gcd:"), let id = Int(comic.id.split(separator: ":").last ?? "") {
                    PanelPunkGCDCredit()
                    if let url = URL(string: "https://www.comics.org/issue/\(id)/") {
                        Link("View issue on GCD", destination: url).font(.subheadline)
                    }
                }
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
                    PanelPunkSynopsis(summary, previewLines: 6)
                }
                if comic.id.hasPrefix("verse:issue:"), let id = Int(comic.id.split(separator: ":").last ?? "") {
                    PanelPunkVerseIssueExtras(id: id)
                }
                if let info = displayed.pullbox, let url = info.locgURL {
                    Link("View on League of Comic Geeks", destination: url).font(.subheadline)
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
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Menu { Button { showArtworkInspector = true } label: { Label("Inspect Artwork", systemImage: "photo") } } label: { Image(systemName: "ellipsis.circle") } } }
        .sheet(isPresented: $showArtworkInspector) {
            NavigationStack { PanelPunkArtworkInspector(comic: comic, current: selectedArtwork ?? PanelPunkDiscovery.cachedArtwork(comic) ?? displayed.cover) { selectedArtwork = $0 } }
        }
        .alert("StreamPunk could not open", isPresented: $streamPunkUnavailable) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Install a StreamPunk build that supports opening movie and TV detail links.")
        }
        .task(id: comic.id) {
            do {
                if (comic.id.hasPrefix("essential:") || comic.id.hasPrefix("adaptation:") || comic.id.hasPrefix("eisner:")),
                   let match = try await PanelPunkDiscovery.searchSeries(comic.title, year: comic.year) {
                    enriched = match.fillingMissing(from: comic)
                    enriched = try await PanelPunkDiscovery.detail(match).fillingMissing(from: comic)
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
        PanelPunkDetailHero(title: displayed.displayTitle,
                            preferred: selectedArtwork ?? PanelPunkDiscovery.cachedArtwork(comic) ?? displayed.cover ?? comic.cover, fallback: comic.cover,
                            coverWidth: coverWidth, topPadding: 28) {
            if let date = displayed.date { Label(date, systemImage: "calendar").font(.subheadline) }
            else if let year = displayed.publicationLabel { Text(year).font(.subheadline) }
            if let publisher = displayed.publisher { Text(publisher).font(.headline) }
            if let count = displayed.issueCount { Text("\(count) issues").font(.footnote) }
            if !displayed.credits.isEmpty { Text(displayed.credits.joined(separator: " · ")).font(.footnote) }
            if !displayed.genres.isEmpty {
                Text(displayed.genres.joined(separator: " · ")).font(.caption).foregroundStyle(.white.opacity(0.85))
            }
            if let info = displayed.pullbox {
                if let price = info.price, let amount = Double(price) {
                    Text(amount.formatted(.currency(code: info.currency ?? "USD"))).font(.footnote)
                }
                if let pulls = info.pulls { Label("\(pulls.formatted()) pulls", systemImage: "chart.bar").font(.footnote) }
            }
            Text("Metadata · \(displayed.provider)").font(.caption).foregroundStyle(.white.opacity(0.75))
        } actions: {
            Button {
                if readingSourceComic == nil { readingSourceComic = displayed }
            } label: {
                Label(readingSourceComic == nil ? "Find Reading Source" : "Reading Sources",
                      systemImage: readingSourceComic == nil ? "magnifyingglass" : "books.vertical")
                    .font(.headline).padding(.horizontal, 20).padding(.vertical, 12)
                    .foregroundStyle(.white).background(Color.red, in: Capsule())
            }.buttonStyle(.plain)
                .disabled(readingSourceComic != nil)
        }
        .padding(.horizontal, -YomiTokens.Layout.screenMargin)
    }

}

private extension Array where Element == String {
    func uniquedSourceNames() -> [String] { Array(Set(self)).sorted() }
}

private struct PanelPunkReadingSources: View {
    let comic: PanelPunkExternalComic
    @AppStorage("ppSourceLayout") private var sourceLayout = PanelPunkIssueLayout.grid.rawValue
    @State private var matches: [Manga] = []
    @State private var challenges: [PanelPunkDiscovery.ReadingVerification] = []
    @State private var verificationSheet: PanelPunkDiscovery.ReadingVerification?
    @State private var retrySourceID: String?
    @State private var cachedIssueCounts: [String: Int] = [:]
    @State private var loading = true
    @State private var error: String?
    @State private var attempt = 0
    @Environment(\.yomiCanvas) private var canvas

    private var layout: PanelPunkIssueLayout { PanelPunkIssueLayout(rawValue: sourceLayout) ?? .grid }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    PanelPunkCaptionHeader(title: "Sources", icon: "books.vertical")
                    if !matches.isEmpty {
                        Text("\(matches.count)").font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    ForEach(PanelPunkIssueLayout.allCases) { option in
                        Button { sourceLayout = option.rawValue } label: {
                            Image(systemName: option.icon)
                                .font(.subheadline.weight(.semibold))
                                .frame(width: 36, height: 36)
                                .foregroundStyle(layout == option ? Color.white : canvas.textPrimary)
                                .background(layout == option ? Color.red : canvas.surface1, in: Capsule())
                        }.buttonStyle(.plain)
                            .accessibilityLabel(option.rawValue + " sources")
                            .accessibilityAddTraits(layout == option ? .isSelected : [])
                    }
                }
                verificationControls
                sourceResults
                if loading {
                    ProgressView(matches.isEmpty ? "Searching enabled sources…" : "Searching remaining sources…").font(.subheadline)
                } else {
                    if matches.isEmpty {
                        ContentUnavailableView("No matching sources", systemImage: "books.vertical",
                                               description: Text(challenges.isEmpty ? (error ?? "No enabled source returned a matching title.") : "Complete the source verification above, then retry."))
                    }
                    HStack {
                        NavigationLink { GlobalSearchView(initialQuery: comic.searchTitle) } label: {
                            Label("Search by Title", systemImage: "magnifyingglass")
                        }
                        Button("Retry", systemImage: "arrow.clockwise") { retrySourceID = nil; attempt += 1 }
                    }.buttonStyle(.bordered)
                }
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: matches.map(\.id)) {
            let ids = matches.map(\.id)
            guard !ids.isEmpty else { return }
            let counts = await Task.detached {
                let groups = (try? ChapterQueries.fetchAllGrouped(mangaIds: ids)) ?? [:]
                return groups.mapValues { chapters in chapters.count }
            }.value
            if !Task.isCancelled { cachedIssueCounts = counts }
        }
        .sheet(item: $verificationSheet) { source in
            CFBypassView(initialURL: source.url, isWebsite: true) {
                // If the first search is still running, restart all sources so
                // those not reached yet aren't silently skipped.
                retrySourceID = loading ? nil : source.id
                attempt += 1
            }
        }
        .task(id: attempt) {
            let target = retrySourceID
            let retained = target == nil ? [] : matches.filter { $0.sourceId != target }
            loading = true
            defer { if !Task.isCancelled { loading = false } }
            error = nil
            if let target { challenges.removeAll { $0.id == target } }
            else { challenges = [] }
            func merge(_ results: [Manga]) -> [Manga] {
                var seen = Set<String>()
                let merged = (results + retained).filter { seen.insert($0.id).inserted }
                // Only a targeted retry can reorder the retained results. Preserve
                // Batcave's priority regardless of which source was verified.
                return merged.filter { isBatcave($0.sourceId) } + merged.filter { !isBatcave($0.sourceId) }
            }
            do {
                let found = try await PanelPunkDiscovery.sourceMatches(comic, onlySourceID: target, verification: { challenge in
                    guard !Task.isCancelled else { return }
                    challenges.removeAll { $0.id == challenge.id }
                    challenges.append(challenge)
                }) { results in
                    if !Task.isCancelled { matches = merge(results) }
                }
                if !Task.isCancelled { matches = merge(found) }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func isBatcave(_ id: String) -> Bool {
        (SourceStatus.sourceName(id) + " " + id).lowercased()
            .filter { $0.isLetter || $0.isNumber }.contains("batcave")
    }

    private var verificationControls: some View {
        let manual = PanelPunkDiscovery.batcaveVerificationOptions().filter { source in
            !challenges.contains { $0.id == source.id } && !matches.contains { $0.sourceId == source.id }
        }
        return VStack(alignment: .leading, spacing: 8) {
            ForEach(challenges) { source in
                VStack(alignment: .leading, spacing: 6) {
                    Label(source.name + " requires verification", systemImage: "shield.lefthalf.filled")
                        .font(.subheadline.weight(.semibold))
                    Text("Open the source website, complete its verification yourself, then tap Done to retry here.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Verify " + source.name, systemImage: "globe") { verificationSheet = source }
                        .buttonStyle(.borderedProminent).tint(.red)
                }
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(canvas.surface1, in: RoundedRectangle(cornerRadius: 10))
            }
            if !loading {
                ForEach(manual) { source in
                    Button("Verify " + source.name, systemImage: "shield") { verificationSheet = source }
                        .buttonStyle(.bordered).tint(.red)
                    Text("If Batcave did not return a result, complete any website verification and retry without leaving this comic.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private var sourceResults: some View {
        switch layout {
        case .grid:
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 135, maximum: 220), spacing: 12)], alignment: .leading, spacing: 12) {
                ForEach(matches) { manga in sourceCard(manga) }
            }
        case .list:
            LazyVStack(spacing: 10) {
                ForEach(matches) { manga in sourceRow(manga) }
            }
        case .row:
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(matches) { manga in sourceCard(manga).frame(width: 160) }
                }
            }.scrollIndicators(.visible)
        }
    }

    private func sourceIcon(_ manga: Manga, size: CGFloat) -> some View {
        let name = SourceStatus.sourceName(manga.sourceId)
        let ext = ExtensionManager.shared.installed.first { $0.id == manga.sourceId }
        let mihon = KeiyoushiRepository.shared.installedSources.first {
            KeiyoushiMapping.sourcePrefix + $0.source.id == manga.sourceId
        }
        return SourceIconBadge(name: name,
                               iconURL: ext?.iconURL ?? mihon.flatMap { URL(string: $0.ext.info.iconURL) }
                                    ?? PanelPunkDiscovery.suwayomiSourceIcon(manga.sourceId),
                               size: size, isMihonIcon: mihon != nil)
    }

    private func sourceCard(_ manga: Manga) -> some View {
        NavigationLink { MangaDetailView(manga: manga) } label: {
            VStack(spacing: 8) {
                sourceIcon(manga, size: 54)
                Text(SourceStatus.sourceName(manga.sourceId)).font(.headline).lineLimit(1)
                Text(manga.title).font(.caption).foregroundStyle(.secondary).lineLimit(2, reservesSpace: true)
                if let count = cachedIssueCounts[manga.id], count > 0 {
                    Text("\(count) cached issues").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.center)
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 155)
            .background(canvas.surface1, in: RoundedRectangle(cornerRadius: 12))
        }.buttonStyle(.plain)
    }

    private func sourceRow(_ manga: Manga) -> some View {
        NavigationLink { MangaDetailView(manga: manga) } label: {
            HStack(spacing: 12) {
                sourceIcon(manga, size: 44)
                VStack(alignment: .leading, spacing: 5) {
                    Text(SourceStatus.sourceName(manga.sourceId)).font(.headline)
                    Text(manga.title).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    HStack(spacing: 8) {
                        if let year = PanelPunkMetron.publicationYear(manga) { Text(year) }
                        if let count = cachedIssueCounts[manga.id], count > 0 { Text("\(count) cached issues") }
                    }.font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").foregroundStyle(.red)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(canvas.surface1, in: RoundedRectangle(cornerRadius: 12))
        }.buttonStyle(.plain)
    }
}

struct PanelPunkDiscoveryPoster: View {
    let comic: PanelPunkExternalComic
    let width: CGFloat
    @AppStorage("ppReleaseRatingOverlay") private var showRating = false
    @AppStorage("ppArtworkRevision") private var artworkRevision = 0

    private var metadata: String? {
        if let rating = comic.averageRating { return "★ " + rating.formatted(.number.precision(.fractionLength(1))) }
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
                PanelPunkExternalDetail(comic: comic, showReadingSources: comic.id.hasPrefix("xoxo:"))
            }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                if let cover = PanelPunkDiscovery.cachedArtwork(comic) ?? comic.cover {
                    CoverImage(url: cover)
                        .frame(width: width, height: width * 1.5).clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(alignment: .topTrailing) {
                            if showRating, let rating = comic.pullbox?.rating, rating.isFinite, rating > 0 {
                                Text(rating.formatted(.number.precision(.fractionLength(1))))
                                    .font(.caption2.bold()).padding(5)
                                    .foregroundStyle(.white).background(.black.opacity(0.85), in: Capsule()).padding(5)
                            }
                        }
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
    var singleLine = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let metadata {
                Text(title).fontWeight(.medium).lineLimit(1, reservesSpace: true)
                Text(metadata).foregroundStyle(.secondary).lineLimit(1, reservesSpace: true)
            } else {
                Text(title).fontWeight(.medium).lineLimit(singleLine ? 1 : 2, reservesSpace: true)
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
                NavigationLink { PanelPunkExternalDetail(comic: comic, showReadingSources: true) } label: {
                    Label("Find Reading Source", systemImage: "magnifyingglass")
                }
            }
        }
    }
}

struct PanelPunkExternalShelf: View {
    let title: String
    let size: Int
    @AppStorage("ppPullboxReleasesEnabled") private var pullboxEnabled = false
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
        case "Top Rated": "star.fill"
        case "Essentials": "star"
        case "Story Arcs": "point.3.connected.trianglepath.dotted"
        default: "person.crop.circle"
        }
    }

    var body: some View {
        PanelPunkShelf {
            if title == "Popular" || title == "Top Rated" {
                NavigationLink { PanelPunkPopularCatalog(seed: comics, topRated: title == "Top Rated") } label: {
                    PanelPunkVerticalShelfLabel(title: title, icon: icon, height: width * 1.5)
                }.buttonStyle(.plain)
            } else if title == "New Releases", !comics.isEmpty {
                NavigationLink {
                    if pullboxEnabled { PanelPunkPullboxCalendar(initialMode: "New Releases", seed: comics) }
                    else { PanelPunkReleaseCatalog(comics: comics, needsRefresh: !loaded) }
                } label: {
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
                ForEach((title == "Popular" || title == "Top Rated") ? Array(comics.prefix(30)) : (title == "New Releases" ? Array(comics.prefix(40)) : comics)) { comic in
                    PanelPunkDiscoveryPoster(comic: comic, width: width)
                        .task(id: comic.id) {
                            guard title == "Popular" || title == "New Releases",
                                  let url = await PanelPunkDiscovery.upgradedArtwork(comic),
                                  !Task.isCancelled,
                                  let index = comics.firstIndex(where: { $0.id == comic.id }) else { return }
                            if PanelPunkDiscovery.manualArtwork(comic.id) == nil { comics[index].cover = url }
                        }
                }
                if !comics.isEmpty && ["New Releases", "Popular", "Top Rated"].contains(title) {
                    NavigationLink {
                        if title == "New Releases" {
                            if pullboxEnabled { PanelPunkPullboxCalendar(initialMode: "New Releases", seed: comics) }
                            else { PanelPunkReleaseCatalog(comics: comics, needsRefresh: !loaded) }
                        } else {
                            PanelPunkPopularCatalog(seed: comics, topRated: title == "Top Rated")
                        }
                    } label: {
                        VStack(spacing: 8) {
                            Image(systemName: "arrow.right.circle").font(.title2)
                            Text("Browse All").font(.caption.bold())
                        }
                        .foregroundStyle(Color.white)
                        .frame(width: width, height: width * 1.5)
                        .background(Color.red, in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Browse All " + title)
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
        .task(id: LoadKey(attempt: attempt, day: day, pullboxEnabled: pullboxEnabled)) { await load() }
        .task(id: LoadKey(attempt: attempt, day: day, pullboxEnabled: pullboxEnabled)) {
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled && !loaded { slow = true }
            try? await Task.sleep(for: .seconds(17))
            if !Task.isCancelled && !loaded { canRetry = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            if title == "Today's Creator" || title == "New Releases" || title == "Popular" || title == "Top Rated" { day = Calendar.current.startOfDay(for: Date()) }
        }
    }

    private struct LoadKey: Hashable { let attempt: Int; let day: Date; let pullboxEnabled: Bool }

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
            if !fresh {
                switch title {
                case "New Releases": try await Task.sleep(for: .milliseconds(1500))
                case "Story Arcs": try await Task.sleep(for: .milliseconds(3500))
                case "Today's Creator": try await Task.sleep(for: .milliseconds(5000))
                default: break
                }
            }
            switch title {
            case "New Releases":
                comics = try await PanelPunkDiscovery.releases(fresh: fresh) { results in
                    comics = results
                }
            case "Popular":
                comics = try await PanelPunkDiscovery.rankedPopular(.issues, fresh: fresh)
            case "Top Rated":
                comics = try await PanelPunkDiscovery.topRated(fresh: fresh)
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
    @Environment(\.yomiCanvas) private var canvas

    init(directory: PanelPunkDiscovery.Directory, initialQuery: String = "") {
        self.directory = directory
        _query = State(initialValue: initialQuery)
    }

    var body: some View {
        Group {
            if let entity {
                PanelPunkEntityComics(directory: directory, entity: entity,
                                      extraFilters: AnyView(directoryFilters),
                                      onBrowseNames: { self.entity = nil })
                    .id(entity.id)
            } else {
                PanelPunkCollectionTitles(name: directory.rawValue, titles: [], external: [],
                                          extraFilters: AnyView(directoryFilters),
                                          directoryResults: AnyView(directoryGrid))
            }
        }
        .onChange(of: query) { _, _ in
            entity = nil
            page = 1
            entities = []
            hasMore = false
            error = nil
            loading = true
        }
        .task(id: Request(query: query, page: page, attempt: attempt)) { await loadEntities() }
    }

    private var directoryFilters: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Search " + directory.rawValue.lowercased(), text: $query)
                .textFieldStyle(.roundedBorder)
            if entity != nil {
                Button("Browse all names", systemImage: "square.grid.2x2") { entity = nil }
                    .buttonStyle(.bordered).tint(.red)
            }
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
            PanelPunkBrowsePagination(page: $page, lastPage: nil, hasMore: hasMore, loading: loading)
        }
    }

    private var directoryGrid: some View {
        VStack(alignment: .leading, spacing: 14) {
            PanelPunkCaptionHeader(title: directory.rawValue, icon: directory.icon, fontSize: 22)
            if let blurb = PanelPunkBrowseCopy.description(directory.rawValue) {
                Text(blurb).font(.subheadline).foregroundStyle(.secondary)
            }
            PanelPunkBrowsePagination(page: $page, lastPage: nil, hasMore: hasMore, loading: loading)
            Text("\(entities.count) names · Choose one to explore comics")
                .font(.caption).foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 105, maximum: 170), spacing: 12)], spacing: 14) {
                ForEach(entities) { entry in
                    Button { entity = entry } label: {
                        directoryCard(entry)
                    }.buttonStyle(.plain)
                }
            }
            if loading {
                ProgressView("Loading names…").frame(maxWidth: .infinity).padding()
            } else {
                if entities.isEmpty {
                    ContentUnavailableView("No names found", systemImage: directory.icon,
                                           description: Text(error ?? "Try another search or check your metadata settings."))
                } else if let error {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                }
                if error != nil { Button("Retry") { attempt += 1 }.buttonStyle(.bordered).tint(.red) }
                PanelPunkBrowsePagination(page: $page, lastPage: nil, hasMore: hasMore, loading: loading)
            }
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func directoryCard(_ entry: PanelPunkDiscovery.Entity) -> some View {
        let cached = UserDefaults.standard.string(forKey: directory.entityCoverCacheKey(entry.id))
        let artwork = (entry.image ?? cached).flatMap(URL.init(string:))
        return VStack(alignment: .leading, spacing: 6) {
            RoundedRectangle(cornerRadius: 9)
                .fill(canvas.surface1)
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let artwork {
                        CoverImage(url: artwork).frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
                    } else {
                        Image(systemName: directory.icon).font(.system(size: 36, weight: .semibold))
                            .foregroundStyle(.red)
                    }
                }.clipShape(RoundedRectangle(cornerRadius: 9))
            Text(entry.name).font(.caption.weight(.semibold)).foregroundStyle(.primary)
                .lineLimit(2, reservesSpace: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }.contentShape(Rectangle())
    }

    private func loadEntities() async {
        let currentPage = page
        let term = query
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        do {
            if currentPage == 1 { try await Task.sleep(for: .milliseconds(650)) }
            let showsFeaturedArcs = directory == .arcs && term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let results = if showsFeaturedArcs {
                try await PanelPunkDiscovery.featuredArcs(fresh: attempt > 0)
            } else {
                try await PanelPunkDiscovery.entities(directory, search: term, page: currentPage, fresh: attempt > 0)
            }
            try Task.checkCancellation()
            var seen = Set<Int>()
            let next = results.filter { seen.insert($0.id).inserted }
            let previous = Set(entities.map(\.id))
            entities = next
            hasMore = !showsFeaturedArcs && !next.isEmpty && (currentPage == 1 || Set(next.map(\.id)) != previous)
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
    var onBrowseNames: (() -> Void)? = nil
    @State private var enrichedEntity: PanelPunkDiscovery.Entity?
    @State private var detailRequested = false
    @State private var artworkRequested = false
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
        .task(id: detailRequested) {
            guard let entity else { return }
            if let detail = try? await PanelPunkDiscovery.entityDetail(directory, entity: entity, cacheOnly: !detailRequested),
               !Task.isCancelled {
                enrichedEntity = detail
                if let image = detail.image {
                    UserDefaults.standard.set(image, forKey: directory.entityCoverCacheKey(entity.id))
                }
            }
        }
        .task(id: artworkRequested) {
            guard artworkRequested, let entity else { return }
            if let artwork = try? await PanelPunkDiscovery.bibliographyCovers(directory, entity: entity, page: page), !Task.isCancelled {
                comics = comics.map { result in
                    var comic = result
                    comic.cover = comic.cover ?? artwork[comic.id]
                    return comic
                }
            }
        }
        .task(id: "\(page):\(attempt)") {
            guard let entity else { loading = false; return }
            loading = true
            defer { if !Task.isCancelled { loading = false } }
            do {
                let results = try await PanelPunkDiscovery.bibliography(directory, entity: entity, page: page, fresh: attempt > 0)
                try Task.checkCancellation()
                let merged = PanelPunkDiscovery.unique(results)
                hasMore = !merged.isEmpty && (page == 1 || Set(merged.map(\.id)) != Set(comics.map(\.id)))
                comics = merged
                error = nil
                loading = false
                if merged.contains(where: { $0.cover == nil }),
                   let artwork = try? await PanelPunkDiscovery.bibliographyCovers(directory, entity: entity, page: page, cacheOnly: !artworkRequested),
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
                if let cover = covers.first,
                   UserDefaults.standard.string(forKey: directory.entityCoverCacheKey(entity.id)) == nil {
                    UserDefaults.standard.set(cover, forKey: directory.entityCoverCacheKey(entity.id))
                }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    @ViewBuilder private var resultsHeader: some View {
        if let onBrowseNames {
            Button("Browse all names", systemImage: "square.grid.2x2", action: onBrowseNames)
                .buttonStyle(.bordered).tint(.red)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        if let image = (enrichedEntity?.image ?? entity?.image).flatMap(URL.init(string:)) {
            CoverImage(url: image).frame(width: 92, height: 138).clipped()
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        if let desc = enrichedEntity?.desc ?? entity?.desc { PanelPunkSynopsis(desc).padding(.vertical) }
        else if !detailRequested, enrichedEntity == nil {
            Button("Load entity details", systemImage: "info.circle") { detailRequested = true }
                .buttonStyle(.borderless).tint(.red)
        }
        if directory.metronPath != nil, !artworkRequested, comics.contains(where: { $0.cover == nil }) {
            Button("Load comic artwork", systemImage: "photo") { artworkRequested = true }
                .buttonStyle(.borderless).tint(.red)
        }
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
            Text("Choose a name to see comics.").font(.footnote).foregroundStyle(.secondary)
        } else if loading {
            ProgressView().padding()
        } else {
            if comics.isEmpty {
                ContentUnavailableView("No comics available", systemImage: "books.vertical", description: error.map { Text($0) })
            }
            if error != nil { Button("Retry") { attempt += 1 }.padding() }
            PanelPunkBrowsePagination(page: $page, lastPage: nil, hasMore: hasMore, loading: loading)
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
    @AppStorage("ppVersePrimary") private var preferVerse = false

    private var versePath: String? {
        switch directory {
        case .characters: "characters"
        case .teams: "teams"
        case .arcs: "story-arcs"
        case .creators: "creators"
        default: nil
        }
    }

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
        NavigationLink {
            if preferVerse, PanelPunkVerse.enabled, let path = versePath {
                PanelPunkVerseDirectory(title: directory.rawValue, path: path)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            NavigationLink {
                                PanelPunkDirectoryView(directory: directory)
                            } label: { Image(systemName: "arrow.triangle.swap") }
                            .accessibilityLabel("Browse original provider")
                        }
                    }
            } else { PanelPunkDirectoryView(directory: directory) }
        } label: {
            PanelPunkHubCircle(name: directory.rawValue, size: size, color: color) { diameter in
                PanelPunkHubCollage(covers: covers, icon: icon, diameter: diameter)
            }
        }
        .buttonStyle(.plain)
        .onAppear {
            covers = (UserDefaults.standard.stringArray(forKey: directory.coverCacheKey) ?? [])
                .compactMap(URL.init(string:))
        }
    }
}


struct PanelPunkPopularCatalog: View {
    @State private var comics: [PanelPunkExternalComic]
    @State private var query = ""
    @State private var ranking: PanelPunkPopularRanking = .issues
    @State private var publisher = ""
    @State private var year = ""
    let topRated: Bool
    @State private var minimumRating = 0.0
    @State private var loading = false
    @State private var error: String?
    @State private var attempt = 0

    init(seed: [PanelPunkExternalComic], topRated: Bool = false) {
        self.topRated = topRated
        _comics = State(initialValue: seed)
        _ranking = State(initialValue: topRated ? .rated : .issues)
    }

    private var filteredComics: [PanelPunkExternalComic] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return comics.filter { comic in
            if !term.isEmpty && !comic.displayTitle.localizedCaseInsensitiveContains(term) { return false }
            if !publisher.isEmpty && comic.publisher != publisher { return false }
            if !year.isEmpty && comic.year.map(String.init) != year { return false }
            if minimumRating > 0 && (comic.averageRating ?? 0) < minimumRating { return false }
            return true
        }
    }

    private var publisherOptions: [String] { Array(Set(comics.compactMap(\.publisher))).sorted() }
    private var yearOptions: [Int] { Array(Set(comics.compactMap(\.year))).sorted(by: >) }
    private var rankingOptions: [PanelPunkPopularRanking] {
        topRated ? [.rated] : [.issues, .series, .rated]
    }

    var body: some View {
        PanelPunkEditorialCatalog(
            title: topRated ? "Top Rated" : "Popular",
            icon: topRated ? "star.fill" : "chart.bar",
            comics: filteredComics,
            sidebar: true
        ) {
            sidebarControls
        } footer: {
            catalogFooter
        }
        .task(id: ranking.rawValue + ":" + String(attempt)) {
            publisher = ""; year = ""; minimumRating = 0
            if attempt == 0 && ranking != (topRated ? .rated : .issues) { comics = [] }
            loading = true
            defer { if !Task.isCancelled { loading = false } }
            do {
                let items = try await PanelPunkDiscovery.rankedPopular(ranking, fresh: attempt > 0, expanded: true)
                try Task.checkCancellation()
                comics = items
                error = nil
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private var sidebarControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("Search Popular", text: $query).textFieldStyle(.roundedBorder)
            ForEach(rankingOptions) { category in
                Button {
                    ranking = category
                } label: {
                    Text(category.rawValue).frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.borderedProminent)
                .tint(ranking == category ? .red : .gray)
            }
            Picker("Publisher", selection: $publisher) {
                Text("All Publishers").tag("")
                ForEach(publisherOptions, id: \.self) { name in Text(name).tag(name) }
            }
            Picker("Release year", selection: $year) {
                Text("All Years").tag("")
                ForEach(yearOptions, id: \.self) { value in Text(String(value)).tag(String(value)) }
            }
            ratingControls
            Button("Refresh catalog") { attempt += 1 }.disabled(loading)
        }
    }

    @ViewBuilder private var ratingControls: some View {
        if ranking == .rated {
            Picker("Minimum rating", selection: $minimumRating) {
                Text("Any rating").tag(0.0)
                Text("4+").tag(4.0)
                Text("4.5+").tag(4.5)
            }
            Text("Average ratings; review counts unavailable.")
                .font(.caption).foregroundStyle(.secondary)
        } else if ranking == .issues && comics.contains(where: { $0.issue == nil }) {
            Text("Showing popular series until issue-level rankings are available.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var catalogFooter: some View {
        if loading { ProgressView("Loading Popular…") }
        if let error { Text(error).font(.footnote).foregroundStyle(.secondary) }
        if filteredComics.isEmpty && !loading && error == nil {
            ContentUnavailableView.search(text: query.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

}

struct PanelPunkArtworkInspector: View {
    let comic: PanelPunkExternalComic
    let current: URL?
    var onUse: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var originalImage: UIImage?
    @State private var currentImage: UIImage?
    @State private var appliedURL: URL?
    @State private var alternativeImage: UIImage?
    @State private var alternative: URL?
    @State private var searching = false
    @State private var report = "Not checked yet"

    private func card(_ title: String, url: URL?, image: UIImage?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            if let image {
                Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 280)
                Text("\(Int(image.size.width * image.scale)) × \(Int(image.size.height * image.scale)) px").font(.caption.monospacedDigit())
            } else {
                Text(url == nil ? "No artwork URL" : "Image unavailable or loading").font(.caption)
            }
            if let url { Text(url.absoluteString).font(.caption2).textSelection(.enabled) }
        }.frame(maxWidth: .infinity, alignment: .topLeading)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(comic.displayTitle).font(.title2.bold())
                Text("Catalog: " + comic.provider).font(.subheadline)
                HStack(alignment: .top, spacing: 12) {
                    card("Original", url: comic.cover, image: originalImage)
                    card("Alternative", url: alternative, image: alternativeImage)
                }
                card("Current preferred artwork", url: appliedURL ?? current, image: currentImage)
                Text(report).font(.footnote).textSelection(.enabled)
                Button {
                    searching = true
                    Task {
                        defer { searching = false }
                        alternative = await PanelPunkDiscovery.upgradedArtwork(comic, retry: true)
                        if let alternative {
                            alternativeImage = await PanelPunkArtwork.image(alternative.absoluteString)
                            report = "Higher-resolution match found. Apply it to change the preferred cover."
                        } else {
                            alternativeImage = nil
                            report = "No higher-resolution exact match returned. Provider availability, matching or request limits may be responsible."
                        }
                    }
                } label: {
                    if searching { ProgressView() } else { Label("Find Better Artwork", systemImage: "magnifyingglass") }
                }.buttonStyle(.borderedProminent).disabled(searching)
                if let alternative, alternativeImage != nil {
                    Button("Apply Alternative Artwork") {
                        PanelPunkDiscovery.applyArtwork(alternative, to: comic.id)
                        appliedURL = alternative
                        currentImage = alternativeImage
                        onUse(alternative)
                        report = "Alternative artwork applied and saved."
                    }.buttonStyle(.borderedProminent)
                    .disabled((appliedURL ?? current) == alternative)
                }
                if let original = comic.cover {
                    Button("Restore Original Artwork") {
                        PanelPunkDiscovery.applyArtwork(original, to: comic.id)
                        appliedURL = original
                        currentImage = originalImage
                        onUse(original)
                        report = "Original artwork restored and saved."
                    }.buttonStyle(.bordered)
                }
            }.padding()
        }
        .navigationTitle("Artwork Inspector")
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
        .task {
            if let url = comic.cover { originalImage = await PanelPunkArtwork.image(url.absoluteString) }
            if let current { currentImage = await PanelPunkArtwork.image(current.absoluteString) }
            alternative = PanelPunkDiscovery.cachedArtwork(comic)
            if let alternative {
                alternativeImage = await PanelPunkArtwork.image(alternative.absoluteString)
                report = "Cached higher-resolution match."
            }
        }
    }
}
