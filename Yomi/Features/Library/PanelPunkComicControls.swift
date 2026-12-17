import SwiftUI
import GRDB
import Kingfisher

struct PanelPunkSynopsis: View {
    private let text: String
    private let previewLines: Int
    @State private var expanded = false
    @State private var limitedHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0

    init(_ summary: String, previewLines: Int = 4) {
        text = Notation.synopsisText(summary)
        self.previewLines = max(4, previewLines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            synopsis.lineLimit(expanded ? nil : previewLines)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .background {
                    ZStack(alignment: .topLeading) {
                        synopsis.lineLimit(previewLines).fixedSize(horizontal: false, vertical: true)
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

/// Shared cache-sized art for the detail foreground and hero background. Keep the
/// library/source cover visible while the preferred metadata image loads.
struct PanelPunkDetailCover: View {
    let preferred: URL?
    var fallback: URL? = nil
    var customPath: String? = nil
    var highResolution = false
    @State private var failed = false
    @State private var softening: CGFloat = 0

    var body: some View {
        Group {
            if let customPath, let image = UIImage(contentsOfFile: customPath) {
                Image(uiImage: image).resizable().scaledToFill()
            } else if let preferred, !failed {
                ZStack {
                    if let fallback, fallback != preferred {
                        KFImage(fallback).coverSized().onlyFromCache().resizable().scaledToFill()
                    }
                    KFImage(preferred)
                        .setProcessor(DownsamplingImageProcessor(size: highResolution ? CGSize(width: 2400, height: 3000) : CGSize(width: 600, height: 900)))
                        .scaleFactor(1)
                        .backgroundDecode()
                        .onSuccess { result in
                            softening = highResolution && result.image.size.width * result.image.scale < 650 ? 1.5 : 0
                        }
                        .placeholder { Color.clear }
                        .onFailure { _ in failed = true }
                        .resizable().scaledToFill()
                }
            } else {
                KFImage(fallback).setProcessor(DownsamplingImageProcessor(size: highResolution ? CGSize(width: 2400, height: 3000) : CGSize(width: 600, height: 900))).scaleFactor(1).resizable().scaledToFill()
            }
        }
        .blur(radius: highResolution ? softening : 0)
        .onChange(of: preferred) { _, _ in failed = false; softening = 0 }
        .clipped()
    }
}

/// The same header geometry, type and artwork treatment for library details,
/// discovery details and the source picker. Actions remain owned by each screen.
struct PanelPunkDetailHero<Metadata: View, Actions: View>: View {
    let title: String
    let preferred: URL?
    var fallback: URL? = nil
    var customPath: String? = nil
    let coverWidth: CGFloat
    var topPadding: CGFloat = 116
    var comicID: String? = nil
    var logoYear: String? = nil
    @ViewBuilder var metadata: Metadata
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .bottom, spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    PanelPunkLogoTitle(name: title, height: 90, variant: "wide", comicID: comicID, year: logoYear) {
                        Text(title)
                            .font(.system(size: 34, weight: .black, design: .default))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    metadata
                }.frame(maxWidth: .infinity, alignment: .leading)
                PanelPunkDetailCover(preferred: preferred, fallback: fallback, customPath: customPath)
                    .frame(width: coverWidth, height: coverWidth * 1.5)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .shadow(color: .black.opacity(0.45), radius: 16, y: 8)
            }
            .padding(.top, topPadding)
            actions
        }
        .foregroundStyle(.white)
        .padding(.horizontal, YomiTokens.Layout.screenMargin)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 24)
        .background(alignment: .top) {
            GeometryReader { geo in
                ZStack {
                    Color.black
                    PanelPunkDetailCover(preferred: preferred, fallback: fallback, customPath: customPath, highResolution: true)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped().opacity(0.85)
                    LinearGradient(colors: [.black.opacity(0.8), .black.opacity(0.15)], startPoint: .leading, endPoint: .trailing)
                    LinearGradient(colors: [.clear, .black.opacity(0.48)], startPoint: .top, endPoint: .bottom)
                }.clipped()
            }.allowsHitTesting(false).accessibilityHidden(true)
        }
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
        #if targetEnvironment(macCatalyst)
        VStack(alignment: .leading, spacing: 10) {
            rail.padding(.horizontal, YomiTokens.Layout.screenMargin)
            ScrollView(.horizontal, showsIndicators: false) {
                content.padding(.horizontal, YomiTokens.Layout.screenMargin)
            }.scrollClipDisabled()
        }
        #else
        ZStack(alignment: .topLeading) {
            rail.opacity(atStart ? 1 : 0)
                .allowsHitTesting(atStart)
                .accessibilityHidden(!atStart)
                .zIndex(atStart ? 1 : 0)
            ScrollView(.horizontal, showsIndicators: false) {
                content.padding(.leading, 54)
                    .padding(.trailing, YomiTokens.Layout.screenMargin)
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.x + geometry.contentInsets.leading <= 0.5
            } action: { _, value in atStart = value }
        }
        #endif
    }
}

struct PanelPunkComicMenu: ViewModifier {
    let manga: Manga
    var available = true
    var categoryID: String? = nil
    var afterChange: () -> Void = {}
    var hideShelfItem: (() -> Void)? = nil
    var hideShelfLabel = "Remove from Shelf"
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
        if let hideShelfItem { Button(hideShelfLabel, systemImage: "eye.slash", action: hideShelfItem) }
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

#if targetEnvironment(macCatalyst)
struct MacShelfCircle: ViewModifier {
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .overlay { Circle().strokeBorder(Color.red, lineWidth: 2).allowsHitTesting(false) }
            .shadow(color: hovering ? Color.red.opacity(0.7) : .clear, radius: 6)
            .scaleEffect(hovering && !reduceMotion ? 1.035 : 1, anchor: .bottom)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: hovering)
            .onHover { hovering = $0 }
    }
}
#endif
