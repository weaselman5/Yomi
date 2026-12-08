import SwiftUI
import GRDB

struct PanelPunkSynopsis: View {
    private let text: String
    @State private var expanded = false
    @State private var limitedHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0

    init(_ summary: String) {
        text = Notation.plainText(summary
            .replacingOccurrences(of: #"(?i)</p\s*>"#, with: "\n\n", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)<br\s*/?>"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"<[a-zA-Z/][^>]*>"#, with: "", options: .regularExpression))
            .replacingOccurrences(of: #"\n[ \t]*\n(?:[ \t]*\n)*"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            synopsis.lineLimit(expanded ? nil : 4)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .background {
                    ZStack(alignment: .topLeading) {
                        synopsis.lineLimit(4).fixedSize(horizontal: false, vertical: true)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { limitedHeight = $0 }
                        synopsis.fixedSize(horizontal: false, vertical: true)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                    }
                    .hidden()
                    .accessibilityHidden(true)
                }
            if fullHeight > limitedHeight + 1 {
                Button(expanded ? "Less" : "More") { expanded.toggle() }
                    .buttonStyle(.borderless).font(.subheadline.bold()).tint(.red)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var synopsis: some View {
        Text(text).font(.subheadline).lineSpacing(4)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PanelPunkFavoriteButton: View {
    let manga: Manga
    @State private var favorite = false
    @State private var error: String?

    var body: some View {
        Button {
            do { favorite = try MangaQueries.toggleFavorite(manga) }
            catch { self.error = error.localizedDescription }
        } label: {
            Image(systemName: favorite ? "heart.fill" : "heart")
                .font(.title3.weight(.semibold))
                .foregroundStyle(favorite ? Color.red : Color.white)
                .frame(minWidth: 44, minHeight: 44)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(favorite ? "Remove from Favorites" : "Add to Favorites")
        .task(id: manga.id) {
            let id = manga.id
            let observation = ValueObservation.tracking { db in
                try Bool.fetchOne(db, sql: "SELECT panelPunkFavorite FROM manga WHERE id = ?", arguments: [id]) ?? false
            }
            do {
                for try await value in observation.values(in: appDatabase, scheduling: .immediate) {
                    favorite = value
                }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
        .yomiToast($error)
    }
}

/// The starting inset moves with the covers while the header stays in place.
struct PanelPunkShelf<Rail: View, Content: View>: View {
    @ViewBuilder var rail: Rail
    @ViewBuilder var content: Content
    @State private var atStart = true

    var body: some View {
        ZStack(alignment: .topLeading) {
            rail.zIndex(atStart ? 1 : 0)
            ScrollView(.horizontal, showsIndicators: false) {
                content.padding(.leading, 54)
                    .padding(.trailing, YomiTokens.Layout.screenMargin)
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.x + geometry.contentInsets.leading <= 0.5
            } action: { _, value in atStart = value }
        }
    }
}

struct PanelPunkComicMenu: ViewModifier {
    let manga: Manga
    var available = true
    var categoryID: String? = nil
    var afterChange: () -> Void = {}
    var hideShelfItem: (() -> Void)? = nil
    var select: (() -> Void)? = nil
    var changeReadingStatus: ((ReadingStatus) -> Void)? = nil
    @State private var destination: Destination?
    @State private var confirmRemove = false
    @State private var message: String?
    @State private var artworkMessage = ""
    @State private var showingArtwork = false
    @State private var searchingArtwork = false

    private enum Destination: String, Identifiable {
        case details, read
        var id: String { rawValue }
    }

    func body(content: Content) -> some View {
        content.contextMenu {
            if available { actions }
        }
        .sheet(item: $destination) { target in
            NavigationStack {
                MangaDetailView(manga: manga, readOnArrival: target == .read)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close") { destination = nil }
                        }
                    }
            }
        }
        .confirmationDialog("Remove from Library?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove from Library", role: .destructive) {
                change { try MangaQueries.setInLibrary(id: manga.id, false) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your reading history will be kept.")
        }
        .alert("Artwork search", isPresented: $showingArtwork) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(artworkMessage)
        }
        .yomiToast($message)
    }

    @ViewBuilder private var actions: some View {
        let saved = (try? MangaQueries.fetchOne(id: manga.id)) ?? manga
        let favorite = (try? MangaQueries.favorite(id: manga.id)) ?? false
        let categories = (try? CategoryQueries.fetchAll()) ?? []
        let assigned = Set(((try? CategoryQueries.categoriesForManga(mangaId: manga.id)) ?? []).map(\.id))

        if let select { Button("Select", systemImage: "checkmark.circle", action: select) }
        if saved.isLocal || SourceStatus.isInstalled(saved) {
            Button(saved.lastReadAt == nil ? "Read" : "Resume", systemImage: "book") { destination = .read }
        }
        Button("View Details", systemImage: "info.circle") { destination = .details }
        Button(favorite ? "Remove from Favorites" : "Add to Favorites", systemImage: favorite ? "heart.slash" : "heart") {
            change { _ = try MangaQueries.toggleFavorite(saved) }
        }

        if saved.inLibrary {
            let unassigned = categories.filter { !assigned.contains($0.id) }
            if !unassigned.isEmpty {
                Menu("Add to List", systemImage: "text.badge.plus") {
                    ForEach(unassigned) { category in
                        Button(category.name) { change { try CategoryQueries.assign(mangaId: manga.id, categoryId: category.id) } }
                    }
                }
            }
        }
        if let categoryID, assigned.contains(categoryID) {
            Button("Remove from List", systemImage: "text.badge.minus") {
                change { try CategoryQueries.unassign(mangaId: manga.id, categoryId: categoryID) }
            }
        } else if !assigned.isEmpty {
            Menu("Remove from List", systemImage: "text.badge.minus") {
                ForEach(categories.filter { assigned.contains($0.id) }) { category in
                    Button(category.name) { change { try CategoryQueries.unassign(mangaId: manga.id, categoryId: category.id) } }
                }
            }
        }

        if let changeReadingStatus {
            Menu("Reading Status", systemImage: "bookmark") {
                ForEach(ReadingStatus.allCases) { status in
                    Button { changeReadingStatus(status) } label: {
                        Label(status.label, systemImage: saved.readingStatus == status ? "checkmark" : status.systemImage)
                    }
                }
            }
        }
        Button("Find Artwork & Metadata", systemImage: "photo.badge.plus") {
            searchingArtwork = true
            Task {
                artworkMessage = await PanelPunkArtwork.recoverArtwork(saved)
                searchingArtwork = false
                showingArtwork = true
            }
        }.disabled(searchingArtwork)
        if let hideShelfItem { Button("Remove from Shelf", systemImage: "eye.slash", action: hideShelfItem) }
        if saved.inLibrary {
            Button("Remove from Library", systemImage: "trash", role: .destructive) { confirmRemove = true }
        }
    }

    private func change(_ update: () throws -> Void) {
        do {
            try update()
            afterChange()
            NotificationCenter.default.post(name: .panelPunkLibraryChanged, object: nil)
        } catch {
            message = error.localizedDescription
        }
    }
}

extension Notification.Name {
    static let panelPunkLibraryChanged = Notification.Name("PanelPunkLibraryChanged")
}
