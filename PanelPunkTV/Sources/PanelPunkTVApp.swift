import SwiftUI
import UIKit
import ImageIO

private let accent = Color(red: 1, green: 0.12, blue: 0.17)
private let cream = Color(red: 1, green: 0.91, blue: 0.75)

private struct TVComic: Codable, Identifiable, Hashable {
    let sourceID: String
    let remoteID: Int
    let path: String?
    let title: String
    let cover: String?
    var id: String { "suwayomi_\(sourceID)_\(remoteID)" }

    init(_ item: SuwayomiMangaItem, sourceID: String) {
        self.sourceID = sourceID
        remoteID = item.id
        path = item.url
        title = item.title
        cover = item.thumbnailUrl
    }
}

private struct TVResume: Codable, Identifiable {
    let comic: TVComic
    let issue: SuwayomiChapterItem
    var progress: TVReadingProgress
    var id: String { "\(comic.id)_c\(issue.id)" }
}

@main struct PanelPunkTVApp: App {
    var body: some Scene {
        WindowGroup {
            #if targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-readerCheck") {
                ReaderCheck()
            } else if ProcessInfo.processInfo.arguments.contains("-batCheck") {
                BatCaveCheck {}
            } else {
                TVHome().preferredColorScheme(.dark)
            }
            #else
            TVHome().preferredColorScheme(.dark)
            #endif
        }
    }
}

private struct TVHome: View {
    @AppStorage("tv.source.address") private var address = ""
    @AppStorage("tv.source.username") private var username = ""
    @AppStorage("tv.source.id") private var serverSource = ""
    private var selectedSource: String {
        get { local?.sourceID ?? serverSource }
        nonmutating set { if local == nil { serverSource = newValue } }
    }
    @AppStorage("tv.reader.default") private var readingMode = TVReadingMode.full
    @AppStorage("tv.hero.rotate") private var rotate = true
    @AppStorage("ppPageTurnSound") private var pageTurnSound = false
    @AppStorage("tv.library") private var libraryData = Data()
    @AppStorage("tv.favorites") private var favoritesData = Data()
    @AppStorage("tv.resume") private var resumeData = Data()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var navigation: [TVComic] = []
    @State private var sourcePicker = false
    @State private var showBatCheck = false
    @State private var sources: [SuwayomiSource] = []
    @State private var popular: [TVComic] = []
    @State private var latest: [TVComic] = []
    @State private var index = 0
    @State private var error: String?
    @State private var password = ""
    @State private var draftAddress = ""
    @State private var draftUsername = ""
    @State private var route = Route.home
    @State private var catalogRefresh = 0
    @State private var loadingCatalog = false
    @State private var needsVerification = false
    @State private var presented: TVReaderPresentation?
    @State private var isOpening = false
    @State private var openError: String?
    @FocusState private var interacting: Bool

    private enum Route: String, CaseIterable { case home = "Home", discover = "Discover", library = "My Library", settings = "Settings" }
    @AppStorage("tv.source.mode") private var mode = ""
    private var local: TVExtension? {
        guard TVExtension.available else { return nil }
        if mode.isEmpty && address.isEmpty { return .xoxocomics }
        return TVExtension(rawValue: mode)
    }
    private var source: TVComicSource? {
        if let local { return TVComicSource(local: local) }
        return try? TVComicSource(address: address, username: username)
    }
    private var namespace: String { local.map { "local-" + $0.rawValue } ?? (address + "\n" + username) }
    private var tag: String { namespace + "\n" + selectedSource + "\n" + String(catalogRefresh) }

    private var history: [TVResume] {
        scoped(resumeData, as: [TVResume].self) ?? []
    }

    private var library: [TVComic] { scoped(libraryData, as: [TVComic].self) ?? [] }
    private var favorites: [TVComic] { scoped(favoritesData, as: [TVComic].self) ?? [] }
    private var heroComics: [TVComic] { Array(unique(history.filter { !$0.progress.completed }.map(\.comic) + (latest.isEmpty ? popular : latest)).prefix(8)) }

    var body: some View {
        NavigationStack(path: $navigation) {
            HStack(spacing: 44) {
                VStack(alignment: .leading, spacing: 18) {
                    if let logo = Bundle.main.url(forResource: "panelpunk-logo", withExtension: "png"),
                       let image = UIImage(contentsOfFile: logo.path) {
                        Image(uiImage: image).resizable().scaledToFit().frame(width: 174, height: 92)
                    } else { Text("PanelPunk").font(.title2.bold()) }
                    ForEach(Route.allCases, id: \.self) { item in
                        Button(item.rawValue) { route = item }
                            .buttonStyle(TVCardStyle(selected: route == item))
                    }
                    Spacer()
                }
                .frame(width: 230)
                .padding(.vertical, 56)
                Group {
                    switch route {
                    case .home: home
                    case .settings: settings
                    case .library: myLibrary
                    case .discover:
                        if let source, !selectedSource.isEmpty {
                            TVCatalog(source: source, sourceID: selectedSource, title: "Discover")
                                .id(tag)
                        } else { empty }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.leading, 55)
            .background(Color.black.ignoresSafeArea())
            .navigationDestination(for: TVComic.self) { comic in
                if let source {
                    TVComicDetail(comic: comic, source: source,
                                  saved: library.contains { $0.id == comic.id }, favorite: favorites.contains { $0.id == comic.id },
                                  resume: history.first { $0.comic.id == comic.id && !$0.progress.completed },
                                  toggleSave: { toggle(comic, data: &libraryData) },
                                  toggleFavorite: { toggle(comic, data: &favoritesData) },
                                  open: { issue in await open(comic, issue: issue) })
                }
            }
        }
        .task(id: tag) {
            #if targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-checkExtensions") {
                await TVEngineCheck.run()
                return
            }
            #endif
            await refresh()
        }
        .task(id: rotate && route == .home && !reduceMotion) {
            guard rotate && route == .home && !reduceMotion else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(12)) } catch { return }
                if !interacting, navigation.isEmpty, presented == nil, !sourcePicker, heroComics.count > 1 {
                    withAnimation(.easeInOut(duration: 0.7)) { index = (index + 1) % heroComics.count }
                }
            }
        }
        .fullScreenCover(isPresented: $showBatCheck) {
            BatCaveCheck {
                mode = TVExtension.batcave.rawValue
                route = .home
                catalogRefresh += 1
            }
        }
        .sheet(isPresented: $sourcePicker) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text("Comic Source").font(.largeTitle.bold())
                    ForEach(sources) { item in
                        Button {
                            selectedSource = item.id
                            sourcePicker = false
                        } label: {
                            Label(item.name, systemImage: item.id == selectedSource ? "checkmark.circle.fill" : "circle")
                        }
                    }
                    Button("Close") { sourcePicker = false }
                }.padding(70)
            }
        }
        .fullScreenCover(item: $presented) { item in
            TVComicReader(title: item.comic.title, issue: item.issue.name, pages: item.pages,
                          source: item.source, progress: item.progress) { state in
                record(item.comic, issue: item.issue, progress: state)
            }
        }
        .alert("Unable to open issue", isPresented: Binding(get: { openError != nil }, set: { if !$0 { openError = nil } })) {
            Button("OK", role: .cancel) { openError = nil }
        } message: { Text(openError ?? "") }
        .overlay { if isOpening { ProgressView("Opening issue").padding(45).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24)) } }
    }

    private var home: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 42) {
                if !heroComics.isEmpty, let source {
                    let comic = heroComics[index % heroComics.count]
                    TVHero(title: comic.title, cover: comic.cover, source: source) {
                        if let resume = history.first(where: { $0.comic.id == comic.id && !$0.progress.completed }) {
                            Button("Resume") { Task { await open(comic, issue: resume.issue) } }
                                .focused($interacting)
                        }
                        NavigationLink(value: comic) { Text("View Comic") }
                            .focused($interacting)
                        Button(library.contains { $0.id == comic.id } ? "Remove from Watchlist" : "Watchlist") {
                            toggle(comic, data: &libraryData)
                        }
                        .focused($interacting)
                    }
                    .id(comic.id)
                    .transition(.opacity)
                } else { empty }
                resumeShelf
                if !latest.isEmpty { shelf("Recently Added", comics: latest) }
                if !popular.isEmpty {
                    shelf("Popular", comics: popular)
                    shelf("Daily Picks", comics: dailyPicks)
                }
                if !library.isEmpty { shelf("Watchlist", comics: library) }
            }
            .padding(.bottom, 70)
        }
    }

    private var dailyPicks: [TVComic] {
        let day = Calendar.current.startOfDay(for: .now).timeIntervalSince1970
        return Array(popular.sorted { dailyScore($0.id, day: day) < dailyScore($1.id, day: day) }.prefix(12))
    }

    private func dailyScore(_ id: String, day: TimeInterval) -> UInt64 {
        (id + String(day)).utf8.reduce(14695981039346656037) { ($0 ^ UInt64($1)) &* 1099511628211 }
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 22) {
            if let local {
                Label(local.name, systemImage: "appletv").font(.headline).foregroundStyle(cream)
            }
            if needsVerification && local == .batcave {
                Text("BatCave denied access").font(.title2.bold())
                Text("BatCave may need a browser check. Test whether verifying on your iPhone helps this TV.")
                    .font(.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Retry on Apple TV") { catalogRefresh += 1 }
                    Button("Test with iPhone") { showBatCheck = true }
                }.buttonStyle(TVCardStyle())
            } else if loadingCatalog {
                ProgressView("Loading catalog…")
            } else {
                Text(error ?? (source == nil ? "Connect a comic source" : "No comics to show yet"))
                    .font(.title2)
                if source != nil {
                    Button("Reload Catalog") { catalogRefresh += 1 }.buttonStyle(TVCardStyle())
                }
            }
            Button("Source Settings") { route = .settings }.buttonStyle(TVCardStyle())
        }
        .frame(maxWidth: 1050, alignment: .leading)
    }

    private var myLibrary: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 42) {
                Text("My Library").font(.largeTitle.bold())
                resumeShelf
                shelf("Watchlist", comics: library)
                shelf("Favorites", comics: favorites)
                shelf("Reading History", comics: unique(history.map(\.comic)))
            }
            .padding(.vertical, 64)
        }
    }

    @ViewBuilder private var resumeShelf: some View {
        let active = history.filter { !$0.progress.completed }
        if !active.isEmpty, let source {
            VStack(alignment: .leading, spacing: 16) {
                Text("Resume Reading").font(.title2.bold())
                ScrollView(.horizontal) {
                    HStack(spacing: 35) {
                        ForEach(active) { item in
                            Button {
                                Task { await open(item.comic, issue: item.issue) }
                            } label: {
                                VStack {
                                    ZStack {
                                        TVArtwork(path: item.comic.cover, source: source, fill: true)
                                            .frame(width: 180, height: 180).clipShape(Circle())
                                        Circle().strokeBorder(accent, lineWidth: 5)
                                        if let count = item.issue.pageCount, count > 0 {
                                            Circle().trim(from: 0, to: min(1, CGFloat(item.progress.page + 1) / CGFloat(count)))
                                                .stroke(cream, lineWidth: 5).rotationEffect(.degrees(-90)).padding(9)
                                        }
                                        Text("Page \(item.progress.page + 1)").font(.caption.bold())
                                            .padding(9).background(.black.opacity(0.8), in: Capsule())
                                    }.frame(width: 180, height: 180)
                                    Text(item.comic.title).lineLimit(1).frame(width: 190)
                                }
                            }
                            .buttonStyle(TVCardStyle())
                            .contextMenu {
                                Button("Remove from Resume", role: .destructive) {
                                    save(history.filter { $0.id != item.id }, into: &resumeData)
                                }
                                Button("Mark as Read") {
                                    var progress = item.progress
                                    progress.completed = true
                                    progress.updated = .now
                                    record(item.comic, issue: item.issue, progress: progress)
                                }
                            }
                        }
                    }.padding(10)
                }.scrollClipDisabled()
            }
        }
    }

    @ViewBuilder private func shelf(_ title: String, comics: [TVComic]) -> some View {
        if let source, !comics.isEmpty {
            VStack(alignment: .leading, spacing: 18) {
                Text(title).font(.title2.bold())
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 28) {
                        ForEach(comics) { comic in TVPoster(comic: comic, source: source) }
                    }.padding(10)
                }
            }
        }
    }

    private var settings: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 25) {
                Text("Settings").font(.largeTitle.bold())
                if TVExtension.available {
                    Button("Test BatCave with iPhone") { showBatCheck = true }
                        .buttonStyle(TVCardStyle())
                    Text("Read directly on Apple TV").font(.headline)
                    ForEach(TVExtension.allCases, id: \.rawValue) { item in
                        Button {
                            mode = item.rawValue
                            catalogRefresh += 1
                        } label: {
                            Label(item.name, systemImage: local == item ? "checkmark.circle.fill" : "circle")
                        }
                        .buttonStyle(TVCardStyle(selected: local == item))
                    }
                    if local != nil {
                        Button("Use Suwayomi") { mode = "server" }
                    }
                }
                if local == nil {
                    TextField("Suwayomi HTTPS URL", text: $draftAddress)
                    TextField("HTTP Basic username", text: $draftUsername)
                    SecureField("HTTP Basic password", text: $password)
                    Button("Save Source Credentials") {
                        guard let source = try? TVComicSource(address: draftAddress, username: draftUsername) else {
                            error = TVSourceError.configuration.localizedDescription
                            return
                        }
                        let account = TVComicSource.account(base: source.base, username: draftUsername)
                        if !password.isEmpty, !TVSourceCredentials.save(password, for: account) {
                            error = "Could not save the password to Keychain."
                            return
                        }
                        address = source.base.absoluteString
                        username = draftUsername
                        password = ""
                        catalogRefresh += 1
                    }
                    if !sources.isEmpty {
                        Button("Comic Source · " + (sources.first { $0.id == selectedSource }?.name ?? "Choose")) {
                            sourcePicker = true
                        }
                    }
                }
                Text("While reading, press Play/Pause for Guided View or Full Page. Use Left and Right to move between panels. Press Select for controls.")
                    .font(.callout).foregroundStyle(.secondary)
                Picker("Default Reading Mode", selection: $readingMode) {
                    ForEach(TVReadingMode.allCases) { Text($0.rawValue).tag($0) }
                }
                Toggle("Rotate Spotlight", isOn: $rotate)
                Toggle("Page Turn Sound", isOn: $pageTurnSound)
                Text("tvOS build \(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—")")
                    .foregroundStyle(.secondary)
                if let error { Text(error).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: 950, alignment: .leading)
            .padding(60)
        }
        .onAppear { draftAddress = address; draftUsername = username }
    }

    private func refresh() async {
        loadingCatalog = false
        needsVerification = false
        error = nil
        guard let source else { sources = []; popular = []; latest = []; return }
        let captured = tag
        sources = []
        popular = []
        latest = []
        index = 0
        loadingCatalog = true
        defer { if captured == tag { loadingCatalog = false } }
        do {
            let available = try await source.sources()
            guard !Task.isCancelled, captured == tag else { return }
            sources = available
            guard let selected = available.first(where: { $0.id == selectedSource }) else {
                if let first = available.first { selectedSource = first.id }
                else { error = "No comics sources are available on this server." }
                return
            }
            let items: SuwayomiMangaPage
            do {
                items = try await source.catalog(selected.id, page: 1)
            } catch TVSourceError.verification where local == .batcave {
                let feed = try await source.catalog(selected.id, page: 1, latest: true)
                guard !Task.isCancelled, captured == tag else { return }
                guard !feed.mangaList.isEmpty else { throw TVSourceError.verification }
                latest = unique(feed.mangaList.map { TVComic($0, sourceID: selected.id) })
                return
            }
            guard !Task.isCancelled, captured == tag else { return }
            popular = unique(items.mangaList.map { TVComic($0, sourceID: selected.id) })
            if selected.supportsLatest {
                let items = try await source.catalog(selected.id, page: 1, latest: true)
                guard !Task.isCancelled, captured == tag else { return }
                latest = unique(items.mangaList.map { TVComic($0, sourceID: selected.id) })
            }
        } catch {
            guard !Task.isCancelled, captured == tag else { return }
            if case TVSourceError.verification = error { needsVerification = true }
            self.error = error.localizedDescription
        }
    }

    private func open(_ comic: TVComic, issue: SuwayomiChapterItem) async {
        guard let source, !isOpening else { return }
        isOpening = true
        defer { isOpening = false }
        do {
            let pages = try await source.pages(comic.remoteID, issue)
            let resume = history.first { $0.comic.id == comic.id && $0.issue.id == issue.id }
            let progress = resume?.progress ?? TVReadingProgress(mode: readingMode)
            let issueWithCount = SuwayomiChapterItem(id: issue.id, index: issue.index, name: issue.name,
                chapterNumber: issue.chapterNumber, pageCount: pages.count, uploadDate: issue.uploadDate,
                scanlator: issue.scanlator, read: issue.read, path: issue.path)
            presented = TVReaderPresentation(comic: comic, issue: issueWithCount, pages: pages, source: source, progress: progress)
        } catch { openError = error.localizedDescription }
    }

    private func unique(_ comics: [TVComic]) -> [TVComic] {
        var seen = Set<String>()
        return comics.filter { seen.insert($0.id).inserted }
    }

    private func toggle(_ comic: TVComic, data: inout Data) {
        var comics = scoped(data, as: [TVComic].self) ?? []
        if comics.contains(where: { $0.id == comic.id }) { comics.removeAll { $0.id == comic.id } }
        else { comics.insert(comic, at: 0) }
        save(comics, into: &data)
    }

    private func record(_ comic: TVComic, issue: SuwayomiChapterItem, progress: TVReadingProgress) {
        let item = TVResume(comic: comic, issue: issue, progress: progress)
        var entries = history.filter { $0.id != item.id }
        entries.insert(item, at: 0)
        save(entries, into: &resumeData)
    }

    private func scoped<T: Codable>(_ data: Data, as type: T.Type) -> T? {
        (try? JSONDecoder().decode([String: T].self, from: data))?[namespace]
    }

    private func save<T: Codable>(_ value: T, into data: inout Data) {
        var entries = (try? JSONDecoder().decode([String: T].self, from: data)) ?? [:]
        entries[namespace] = value
        if let encoded = try? JSONEncoder().encode(entries) { data = encoded }
    }
}

private struct TVReaderPresentation: Identifiable {
    let comic: TVComic
    let issue: SuwayomiChapterItem
    let pages: [TVComicPage]
    let source: TVComicSource
    let progress: TVReadingProgress
    var id: String { "\(comic.id)_c\(issue.id)" }
}

private struct TVCardStyle: ButtonStyle {
    var selected = false
    func makeBody(configuration: Configuration) -> some View {
        TVCardBody(label: configuration.label, pressed: configuration.isPressed, selected: selected)
    }
}

private struct TVCardBody<Label: View>: View {
    let label: Label
    let pressed: Bool
    let selected: Bool
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        label.padding(8)
            .background(focused || selected ? accent.opacity(0.34) : .clear, in: RoundedRectangle(cornerRadius: 13))
            .scaleEffect(pressed ? 0.97 : focused && !reduceMotion ? 1.045 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: focused)
    }
}

private struct TVArtwork: View {
    let path: String?
    let source: TVComicSource
    var fill = false
    @State private var image: UIImage?

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color(white: 0.14)
                if let image {
                    Image(uiImage: image).resizable().aspectRatio(contentMode: fill ? .fill : .fit)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                } else {
                    Image(systemName: "book.closed").foregroundStyle(.secondary)
                }
            }.clipped()
        }
        .task(id: source.artwork(path)) {
            image = nil
            guard let url = source.artwork(path),
                  let bytes = try? await source.request(url), !Task.isCancelled else { return }
            let decoded = await Task.detached(priority: .utility) {
                guard let input = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil as CGImage? }
                return CGImageSourceCreateThumbnailAtIndex(input, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: fill ? 1400 : 900,
                    kCGImageSourceShouldCacheImmediately: true
                ] as CFDictionary)
            }.value
            if let decoded, !Task.isCancelled { image = UIImage(cgImage: decoded) }
        }
        .accessibilityHidden(true)
    }
}

private struct TVPoster: View {
    let comic: TVComic
    let source: TVComicSource
    var body: some View {
        NavigationLink(value: comic) {
            VStack(alignment: .leading, spacing: 8) {
                TVArtwork(path: comic.cover, source: source, fill: true)
                    .frame(width: 188, height: 282).clipShape(RoundedRectangle(cornerRadius: 10))
                Text(comic.title).font(.caption).lineLimit(1).frame(width: 188, alignment: .leading)
            }
        }
        .buttonStyle(TVCardStyle())
    }
}

struct TVActionStyle: ButtonStyle {
    @Environment(\.isFocused) private var focused
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(focused ? Color.black : Color.white)
            .padding(.horizontal, 26).padding(.vertical, 16)
            .background(focused ? Color.white : Color(white: 0.20), in: Capsule())
            .scaleEffect(configuration.isPressed ? 0.96 : focused ? 1.06 : 1)
    }
}

private struct TVHero<Controls: View>: View {
    let title: String
    let cover: String?
    let source: TVComicSource
    var synopsis: String? = nil
    @ViewBuilder let controls: () -> Controls
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drift = false

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Color.black
                TVArtwork(path: cover, source: source, fill: true)
                    .scaleEffect(drift ? 1.07 : 1)
                    .frame(width: geometry.size.width * 0.68)
                    .clipped()
                    .mask(LinearGradient(stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black.opacity(0.26), location: 0.22),
                        .init(color: .black.opacity(0.73), location: 0.47),
                        .init(color: .black, location: 0.70)
                    ], startPoint: .leading, endPoint: .trailing))
                    .frame(maxWidth: .infinity, alignment: .trailing)
                LinearGradient(colors: [.black, .black.opacity(0.75), .clear],
                               startPoint: .leading, endPoint: UnitPoint(x: 0.72, y: 0.5))
                LinearGradient(colors: [.clear, .black.opacity(0.83)], startPoint: .center, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 24) {
                    Text(title).font(.system(size: 60, weight: .bold)).lineLimit(3)
                    if let synopsis {
                        Text(synopsis).font(.callout).lineLimit(4)
                            .frame(maxWidth: geometry.size.width * 0.47, alignment: .leading)
                    }
                    HStack(spacing: 18, content: controls)
                        .buttonStyle(TVActionStyle())
                }
                .frame(maxWidth: geometry.size.width * 0.68, alignment: .leading)
                .padding(40)
            }.clipped()
        }
        .frame(height: 580)
        .onAppear {
            if !reduceMotion {
                withAnimation(.easeInOut(duration: 16).repeatForever(autoreverses: true)) { drift = true }
            }
        }
    }
}

private struct TVComicDetail: View {
    let comic: TVComic
    let source: TVComicSource
    let saved: Bool
    let favorite: Bool
    let resume: TVResume?
    let toggleSave: () -> Void
    let toggleFavorite: () -> Void
    let open: (SuwayomiChapterItem) async -> Void
    @State private var detail: SuwayomiMangaDetail?
    @State private var issues: [SuwayomiChapterItem] = []
    @State private var error: String?
    @State private var retry = 0

    private var key: String { "tv.issues." + source.scope + "." + comic.id }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 25) {
                TVHero(title: comic.title, cover: detail?.thumbnailUrl ?? comic.cover,
                       source: source, synopsis: detail?.description) {
                    if let resume {
                        Button("Resume") { Task { await open(resume.issue) } }
                    } else if let first = issues.first {
                        Button("Read") { Task { await open(first) } }
                    }
                    Button(saved ? "In Watchlist" : "Watchlist", action: toggleSave)
                    Button(favorite ? "Favorited" : "Favorite", action: toggleFavorite)
                }
                VStack(alignment: .leading, spacing: 18) {
                    if let author = detail?.author { Text(author).foregroundStyle(.secondary) }
                    if let genre = detail?.genre, !genre.isEmpty {
                        Text(genre.joined(separator: " · ")).foregroundStyle(.secondary)
                    }
                    Text("Issues").font(.title2.bold())
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 325), alignment: .leading)], alignment: .leading, spacing: 20) {
                        ForEach(issues) { issue in
                            Button(issue.name) { Task { await open(issue) } }
                                .buttonStyle(TVActionStyle()).lineLimit(1).minimumScaleFactor(0.7)
                        }
                    }
                    if let error {
                        Text(error)
                        Button("Retry Issues") { retry += 1 }
                    } else if issues.isEmpty {
                        ProgressView("Loading issues")
                    }
                }.padding(.horizontal, 55)
            }.padding(.bottom, 55)
        }
        .background(Color.black.ignoresSafeArea())
        .task { detail = try? await source.detail(comic.remoteID, path: comic.path) }
        .task(id: retry) {
            if let data = UserDefaults.standard.data(forKey: key),
               let cached = try? JSONDecoder().decode([SuwayomiChapterItem].self, from: data) { issues = cached }
            error = nil
            do {
                let fetched = try await source.issues(comic.remoteID, path: comic.path).sorted { $0.index < $1.index }
                guard !Task.isCancelled else { return }
                issues = fetched
                if fetched.isEmpty { error = "This source has no issues for this comic." }
                if let data = try? JSONEncoder().encode(issues) { UserDefaults.standard.set(data, forKey: key) }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}

private struct TVCatalog: View {
    let source: TVComicSource
    let sourceID: String
    let title: String
    @State private var comics: [TVComic] = []
    @State private var input = ""
    @State private var query = ""
    @State private var page = 1
    @State private var more = false
    @State private var error: String?
    @State private var loading = false
    @State private var attempt = 0
    @State private var alphabetical = false

    var body: some View {
        HStack(alignment: .top, spacing: 36) {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 210))], spacing: 24) {
                    ForEach(alphabetical ? comics.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending } : comics) {
                        TVPoster(comic: $0, source: source)
                    }
                }
                if loading { ProgressView().padding() }
                if let error { Text(error).padding(); Button("Retry") { attempt += 1 } }
                else if more { Button("Load More") { page += 1 }.padding() }
                else if comics.isEmpty, !loading { Text("No comics found").padding() }
            }
            VStack(alignment: .leading, spacing: 25) {
                Text(title).font(.title2.bold())
                TextField("Comic title", text: $input).onSubmit { search(input) }
                Button("Search") { search(input) }
                Toggle("Sort Loaded Titles A–Z", isOn: $alphabetical)
                Button("Reset") { input = ""; alphabetical = false; search("") }
            }.frame(width: 350)
        }
        .padding(55)
        .background(Color.black.ignoresSafeArea())
        .task(id: "\(query)\n\(page)\n\(attempt)") {
            let requestedPage = page
            loading = true
            error = nil
            defer { if !Task.isCancelled { loading = false } }
            do {
                let result = try await source.catalog(sourceID, page: requestedPage, search: query)
                guard !Task.isCancelled else { return }
                if requestedPage == 1 { comics = [] }
                var seen = Set(comics.map(\.id))
                comics += result.mangaList.map { TVComic($0, sourceID: sourceID) }
                    .filter { seen.insert($0.id).inserted }
                more = result.hasNextPage
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func search(_ text: String) {
        query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        page = 1
        attempt += 1
    }
}
