import SwiftUI
import Kingfisher

// MARK: - MangaCoverCell

struct MangaCoverCell: View {
    let manga: Manga
    var isSelecting: Bool = false
    var isSelected: Bool = false
    var onLongPress: (() -> Void)? = nil
    var onSelect: (() -> Void)? = nil
    var onReadingStatusChange: ((ReadingStatus) -> Void)? = nil
    var categoryID: String? = nil
    @Environment(\.yomiCanvas) private var canvas
    @State private var unreadCount: Int = 0
    @State private var downloadedCount: Int = 0
    @State private var sourceName: String? = nil
    @State private var sourceMissing = false
    @State private var dbInLibrary: Bool = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Navigation link — disabled while in selection mode
            NavigationLink {
                MangaDetailView(manga: manga)
            } label: {
                cellContent
            }
            .buttonStyle(.plain)
            .disabled(isSelecting)

            // Transparent tap target in selection mode
            if isSelecting {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { onSelect?() }
            }
        }
        .modifier(PanelPunkComicMenu(manga: manga, available: !isSelecting, categoryID: categoryID,
                                    select: onLongPress, changeReadingStatus: onReadingStatusChange))
        .overlay(alignment: .topLeading) {
            if isSelecting {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .fontWeight(.semibold)
                    .foregroundStyle(isSelected ? AppSettings.shared.accentForeground : .white)
                    .background(
                        Circle()
                            .fill(isSelected ? Color.accentColor : Color.black.opacity(0.35))
                            .padding(1)
                    )
                    .padding(6)
            }
        }
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: YomiTokens.Radius.cover)
                    .stroke(Color.accentColor, lineWidth: 2.5)
            }
        }
        .task(id: manga.id) {
            async let unread   = Task.detached { (try? ChapterQueries.fetchUnread(mangaId: manga.id))?.count ?? 0 }.value
            async let dlCount  = Task.detached { (try? ChapterQueries.downloadedCount(mangaId: manga.id)) ?? 0 }.value
            async let dbManga  = Task.detached { try? MangaQueries.fetchOne(id: manga.id) }.value
            let (u, d, fetched) = await (unread, dlCount, dbManga)
            unreadCount            = u
            downloadedCount        = d
            dbInLibrary            = fetched?.inLibrary ?? false
            sourceName = ExtensionManager.shared.installed.first(where: { $0.id == manga.sourceId })?.name
            sourceMissing = !SourceStatus.isInstalled(manga)
        }
    }

    /// One grey line under the title: "Source missing" (S147, e.g. an imported title whose extension isn't added),
    /// "3 unread", "In library", or the source.
    /// S138 calm design: nothing is drawn on the cover itself (RESEARCH §26).
    private var metaLine: some View {
        let showNew = unreadCount > 0 && AppSettings.shared.showUnreadBadge
        let inLibraryHere = !manga.inLibrary && dbInLibrary
        return HStack(spacing: 0) {
            if sourceMissing {
                Text("Source missing")
            } else if showNew {
                // Just the count — "902 unread · MangaDex" doesn't fit a 3-column cell.
                Text("\(min(unreadCount, 999)) unread").foregroundStyle(Color.accentColor)
            } else if inLibraryHere {
                Text("In library").foregroundStyle(Color.accentColor)
            } else if let name = sourceName {
                Text(name)
            }
            if downloadedCount > 0 {
                Text(" ")
                Image(systemName: "arrow.down.circle")
                    .accessibilityLabel("Downloaded")
            }
        }
        .font(.footnote)
        .foregroundStyle(canvas.textSecondary)
        .lineLimit(1)
    }

    private var cellContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if let customPath = manga.resolvedCustomCoverPath,
                   let uiImage = UIImage(contentsOfFile: customPath) {
                    Image(uiImage: uiImage)
                        .resizable()
                        .aspectRatio(2 / 3, contentMode: .fill)
                } else {
                    KFImage(manga.coverURL)
                        .coverSized()
                        .keiyoushiCoverFallback(manga.coverURL)
                        .placeholder { SkeletonView(showIcon: false) }
                        .fade(duration: 0.2)
                        .resizable()
                        .aspectRatio(2 / 3, contentMode: .fill)
                }
            }
            .coverAspectSized()
            .clipShape(RoundedRectangle(cornerRadius: YomiTokens.Radius.cover))
            .coverHairline()
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: YomiTokens.Radius.cover)
                        .fill(Color.accentColor.opacity(0.16))
                }
            }

            Text(manga.title)
                .font(.subheadline)
                .lineLimit(2)
                .foregroundStyle(canvas.textPrimary)
                .padding(.top, 7)

            metaLine
                .padding(.top, 2)
        }
    }
}

// MARK: - SkeletonView

private struct SkeletonView: View {
    let showIcon: Bool

    @State private var shimmerPhase: CGFloat = 0

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 0)
                .fill(
                    LinearGradient(
                        colors: [
                            Color.secondary.opacity(0.15),
                            Color.secondary.opacity(0.35),
                            Color.secondary.opacity(0.15)
                        ],
                        startPoint: UnitPoint(x: shimmerPhase - 0.5, y: 0),
                        endPoint:   UnitPoint(x: shimmerPhase + 0.5, y: 0)
                    )
                )
                .onAppear {
                    withMotion(.linear(duration: 1.2).repeatForever(autoreverses: false)) {
                        shimmerPhase = 1
                    }
                }

            if showIcon {
                Image(systemName: "photo")
                    .font(.title2)
                    .foregroundStyle(.secondary.opacity(0.6))
            }
        }
    }
}

// MARK: - MangaListRow

struct MangaListRow: View {
    let manga: Manga
    let unreadCount: Int
    var isSelecting: Bool = false
    var isSelected: Bool = false
    @Environment(\.yomiCanvas) private var canvas

    var body: some View {
        HStack(spacing: 12) {
            if isSelecting {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color.accentColor : canvas.textSecondary)
            }

            Group {
                if let customPath = manga.resolvedCustomCoverPath,
                   let uiImage = UIImage(contentsOfFile: customPath) {
                    Image(uiImage: uiImage).resizable().scaledToFill()
                } else {
                    KFImage(manga.coverURL)
                        .coverSized()
                        .keiyoushiCoverFallback(manga.coverURL)
                        .placeholder { canvas.surface2 }
                        .fade(duration: 0.2)
                        .resizable()
                        .scaledToFill()
                }
            }
            .frame(width: 48, height: 68)
            .clipShape(RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 4) {
                Text(manga.title)
                    .font(YomiTokens.Font.grotesk(YomiTokens.TypeScale.body))
                    .foregroundStyle(canvas.textPrimary)
                    .lineLimit(2)
                Text(manga.author ?? manga.sourceId)
                    .font(YomiTokens.Font.grotesk(YomiTokens.TypeScale.footnote))
                    .foregroundStyle(canvas.textSecondary)
                    .lineLimit(1)
                if unreadCount > 0 {
                    Text(verbatim: "\(unreadCount) unread")
                        .font(YomiTokens.Font.mono(YomiTokens.TypeScale.footnote))
                        .foregroundStyle(Color.accentColor)
                }
            }
            Spacer()
            if !isSelecting {
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(canvas.textSecondary.opacity(0.6))
            }
        }
        .padding(.vertical, 8)
    }
}

// MARK: - Preview

#Preview {
    MangaCoverCell(manga: Manga(
        id: "1", path: "/chainsaw-man", sourceId: "en.mangadex",
        title: "Chainsaw Man", coverURL: nil, summary: nil,
        author: "Tatsuki Fujimoto", artist: "Tatsuki Fujimoto",
        status: .ongoing, genres: ["Acción", "Horror"],
        inLibrary: true, isLocal: false, lastReadAt: nil, lastUpdatedAt: nil, readingSeconds: 0
    ))
    .frame(width: 160)
    .padding()
}
