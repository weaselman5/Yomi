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
