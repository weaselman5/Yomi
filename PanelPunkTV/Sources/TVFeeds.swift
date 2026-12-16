import SwiftUI

struct TVRowOrder: RawRepresentable {
    static let defaults: [TVRow] = [.resume,.latest,.daily,.books,.discover,.watchlist,.releases,.soon,.anticipated,.newSeries,.popular,.rated,.essentials,.arcs,.creator,.favorites,.history]
    var rows = defaults
    var hidden = Set<TVRow>()
    var visible: [TVRow] { rows.filter { !hidden.contains($0) } }
    init() {}
    init?(rawValue: String) {
        guard let parts = try? JSONDecoder().decode([[String]].self, from: Data(rawValue.utf8)), parts.count == 2 else { return nil }
        var used = Set<TVRow>()
        rows = (parts[0].compactMap(TVRow.init(rawValue:)) + Self.defaults).filter { used.insert($0).inserted }
        hidden = Set(parts[1].compactMap(TVRow.init(rawValue:)))
    }
    var rawValue: String {
        let values = [rows.map(\.rawValue), hidden.map(\.rawValue).sorted()]
        return String(decoding: (try? JSONEncoder().encode(values)) ?? Data(), as: UTF8.self)
    }
}

struct TVRowsEditor: View {
    @AppStorage("tv.home.rows") private var order = TVRowOrder()
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("Home Rows").font(TVType.heading)
                Text("Move or hide rows in either layout. Empty rows appear when content is available.").font(TVType.metadata)
                ForEach(order.rows, id: \.self) { row in
                    HStack(spacing: 24) {
                        Button {
                            var updated = order
                            if updated.hidden.contains(row) { updated.hidden.remove(row) }
                            else if updated.visible.count > 1 { updated.hidden.insert(row) }
                            order = updated
                        } label: {
                            Label(row.rawValue, systemImage: order.hidden.contains(row) ? "circle" : "checkmark.circle.fill")
                                .frame(width: 500, alignment: .leading)
                        }
                        ForEach([-1,1], id: \.self) { delta in
                            Button {
                                guard let i = order.rows.firstIndex(of: row), order.rows.indices.contains(i + delta) else { return }
                                var next = order
                                next.rows.swapAt(i, i + delta)
                                order = next
                            } label: { Image(systemName: delta < 0 ? "arrow.up" : "arrow.down") }
                            .accessibilityLabel(delta < 0 ? "Move up" : "Move down")
                        }
                    }
                }
                Button("Restore Default Rows") { order = TVRowOrder() }
            }.buttonStyle(TVActionStyle()).padding(60)
        }.background(Color.black.ignoresSafeArea())
    }
}

@MainActor final class TVFeeds: ObservableObject {
    @Published var shelves: [TVRow:[TVComic]] = [:]
    @Published var diagnostics: [String:String] = [:]
    @Published var releases: [TVComic] = []
    @Published var upcoming: [TVComic] = []
    private func put(_ row: TVRow, _ values: [PanelPunkExternalComic]) {
        guard !Task.isCancelled else { return }
        let entries = Array(PanelPunkDiscovery.unique(values).prefix(24))
        shelves[row] = entries.map { TVComic($0) }
        diagnostics[row.rawValue] = "\(entries.count) titles"
    }
    private func failed(_ name: String, _ error: Error) {
        guard !Task.isCancelled else { return }
        diagnostics[name] = error.localizedDescription
    }
    func load(rows: [TVRow]) async {
        shelves = [:]
        diagnostics = [:]
        releases = []
        upcoming = []
        if rows.contains(.essentials) { put(.essentials, PanelPunkDiscovery.essentials) }
        let metron = !PanelPunkMetron.token().isEmpty
        if !PanelPunkPullbox.enabled && !metron { shelves[.releases] = [] }
        if (rows.contains(.releases) || rows.contains(.newSeries)), PanelPunkPullbox.enabled || metron {
            do {
                let current = try await PanelPunkDiscovery.releases()
                if Task.isCancelled { return }
                releases = current.map { TVComic($0) }
                put(.releases, current)
                put(.newSeries, current.filter { Double($0.issue ?? "") == 1 })
            } catch { failed("New Releases", error) }
        }
        if !Task.isCancelled, PanelPunkPullbox.enabled, rows.contains(.soon) || rows.contains(.anticipated) {
            do {
                let upcoming = try await PanelPunkPullbox.upcoming().flatMap { PanelPunkPullbox.comics($0) }
                if Task.isCancelled { return }
                self.upcoming = PanelPunkDiscovery.unique(upcoming).map { TVComic($0) }
                put(.soon, upcoming.sorted { ($0.date ?? "") < ($1.date ?? "") })
                put(.anticipated, upcoming.sorted(by: PanelPunkPullbox.popularityOrder))
            } catch { failed("Coming Soon", error) }
        }
        if !Task.isCancelled, rows.contains(.rated), !PanelPunkProviderSecrets.read("verse").isEmpty {
            do { put(.rated, try await PanelPunkDiscovery.topRated()) } catch { failed("Top Rated", error) }
        }
        if !Task.isCancelled, rows.contains(.arcs), !PanelPunkArtwork.apiKey().isEmpty {
            do {
                let arcs = try await PanelPunkDiscovery.featuredArcs()
                put(.arcs, arcs.map { .init(id: "arc:\($0.id)", title: $0.name, cover: $0.image.flatMap(URL.init(string:)), summary: $0.desc) })
            } catch { failed("Story Arcs", error) }
        }
        if !Task.isCancelled, rows.contains(.creator), metron {
            do {
                let result = try await PanelPunkDiscovery.spotlight(on: Date())
                put(.creator, result.comics)
                diagnostics["Today's Creator"] = result.entity.name
            } catch { failed("Today's Creator", error) }
        }
    }

    static func enrich(_ title: String) async -> PanelPunkExternalComic? {
        let year = PanelPunkMetron.year(title)
        let clean = PanelPunkMetron.base(title)
        if !PanelPunkMetron.token().isEmpty || !PanelPunkArtwork.apiKey().isEmpty,
           let match = try? await PanelPunkDiscovery.searchSeries(clean, year: year) {
            return (try? await PanelPunkDiscovery.detail(match, includeSeriesCredits: true)) ?? match
        }
        if PanelPunkGCD.installed {
            return await Task.detached { try? PanelPunkGCD.match(clean, year: year)?.comic }.value
        }
        return nil
    }
}

struct TVLogoTitle: View {
    let title: String
    let comicID: String?
    @AppStorage("tv.logos") private var enabled = false
    @AppStorage("tv.coverRevision") private var revision = 0
    @State private var image: UIImage?
    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: 640, maxHeight: 125, alignment: .leading)
                    .accessibilityLabel(title)
            } else {
                Text(title).font(TVType.hero).lineLimit(2).minimumScaleFactor(0.65)
            }
        }
        .task(id: title + String(enabled) + String(revision)) {
            image = nil
            if let comicID, let local = UIImage(contentsOfFile: TVFiles.file("logo-" + comicID).path) {
                image = local
            } else if enabled {
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                let logo = await PanelPunkLogoComics.logo(PanelPunkMetron.base(title), comicID: comicID)
                if !Task.isCancelled { image = logo }
            }
        }
    }
}

struct TVProviderSettings: View {
    @ObservedObject var feeds: TVFeeds
    @AppStorage("tv.provider.generation") private var generation = 0
    @AppStorage("ppPullboxReleasesEnabled") private var releases = false
    @AppStorage("tv.logos") private var logos = false
    @AppStorage("ppVersePrimary") private var preferVerse = false
    @AppStorage("tv.verse.safe") private var safe = false
    @State private var message = ""
    @State private var busy = false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                Text("Metadata Providers").font(TVType.heading)
                Text("Release discovery").font(TVType.title)
                Toggle("Pullbox · New and upcoming releases", isOn: $releases)
                    .onChange(of: releases) { _,_ in generation += 1 }
                Text("Discovery and metadata").font(TVType.title)
                ForEach(["verse","gcd","metron","cv"], id: \.self) { key in
                    NavigationLink { TVCredential(key: key) } label: {
                        Label(TVCredential.names[key] ?? key, systemImage: PanelPunkProviderSecrets.read(key).isEmpty ? "key" : "checkmark.circle.fill")
                    }.buttonStyle(TVActionStyle())
                }
                Toggle("Logo Comics · Title artwork", isOn: $logos)
                Toggle("Prefer VerseDB for supported directories", isOn: $preferVerse)
                Toggle("VerseDB · Only age-rated, non-explicit issues", isOn: $safe)
                    .onChange(of: safe) { _,_ in generation += 1 }
                Text("Offline Grand Comics Database").font(TVType.title)
                Text("A verified local index for series, issues and related titles. Apple TV may reclaim cached data.")
                    .font(TVType.metadata).foregroundStyle(.secondary)
                Button(PanelPunkGCD.installed ? "Update Offline Database" : "Install Offline Database") {
                    busy = true
                    message = "Downloading and verifying…"
                    Task {
                        do { try await PanelPunkGCD.install(); message = "Installed · " + PanelPunkGCD.dumpDate }
                        catch { message = error.localizedDescription }
                        busy = false
                    }
                }.disabled(busy)
                if !message.isEmpty { Text(message).font(TVType.metadata) }
                Text("API Diagnostics").font(TVType.section)
                Button("Refresh Discovery") { generation += 1 }
                ForEach(feeds.diagnostics.keys.sorted(), id: \.self) { name in
                    Text(name + " · " + (feeds.diagnostics[name] ?? "")).font(TVType.metadata)
                }
                Button("Test Logo Comics") {
                    Task {
                        do { feeds.diagnostics["Logo Comics"] = "\(try await PanelPunkLogoComics.test()) publisher logos" }
                        catch { feeds.diagnostics["Logo Comics"] = error.localizedDescription }
                    }
                }
            }.frame(maxWidth: 1060, alignment: .leading).padding(60)
        }.background(Color.black.ignoresSafeArea())
    }
}

struct TVCredential: View {
    static let names = ["verse":"VerseDB","gcd":"Grand Comics Database","metron":"Metron","cv":"Comic Vine"]
    let key: String
    @AppStorage("tv.provider.generation") private var generation = 0
    @State private var input = ""
    @State private var status = ""
    @State private var saved = false
    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            Text(Self.names[key] ?? key).font(TVType.heading)
            Text(key == "gcd" ? "Optional token for online issue details. Offline searches need no key." : "Saved in the Keychain on this Apple TV only.")
            SecureField(key == "cv" ? "API key" : "API token", text: $input)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            HStack {
                Button("Save on TV") {
                    let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !value.isEmpty, PanelPunkProviderSecrets.save(key, token: value) else { status = "Could not save credential."; return }
                    saved = true
                    status = "Saved"
                    input = ""
                    generation += 1
                }
                if saved {
                    Button("Remove from TV") {
                        PanelPunkProviderSecrets.remove(key)
                        saved = false
                        generation += 1
                        status = "Removed"
                    }
                }
            }.buttonStyle(TVActionStyle())
            Text(status).foregroundStyle(.secondary)
        }.frame(maxWidth: 920).onAppear {
            saved = !PanelPunkProviderSecrets.read(key).isEmpty
            status = saved ? "Saved in Keychain" : "No credential saved"
        }
    }
}
