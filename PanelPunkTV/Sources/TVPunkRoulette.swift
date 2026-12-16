import SwiftUI
import UIKit
import AVFoundation

// Keep the same spin timing, wall geometry and non-repeating draws as StreamPunk TV.
struct TVRouletteDeck {
    private var dealt = Set<String>()
    private var last: String?

    mutating func draw(_ candidates: [TVComic]) -> TVComic? {
        let fresh = candidates.filter { !dealt.contains($0.id) }
        let alternatives = candidates.filter { $0.id != last }
        guard let winner = fresh.randomElement() ?? alternatives.randomElement() ?? candidates.first else { return nil }
        if fresh.isEmpty { dealt.removeAll() }
        last = winner.id
        dealt.insert(winner.id)
        return winner
    }
}

struct TVPunkRoulette: View {
    let candidates: [TVComic]
    let collection: TVCollection
    let source: TVComicSource
    let open: (TVComic, SuwayomiChapterItem) async -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("ppRouletteSound") private var rouletteSound = true
    @AppStorage("tv.coverRevision") private var revision = 0
    @State private var deck = TVRouletteDeck()
    @State private var spin = UUID()
    @State private var completedSpin: UUID?
    @State private var picked: TVComic?
    @State private var tiles: [TVComic] = []
    @State private var wallStarted: Date?
    @State private var winningTileIndex = 0
    @State private var artwork: [String:UIImage] = [:]
    @State private var logoFlash = false
    @State private var roulettePlayer: AVAudioPlayer?
    @State private var starting = false
    @State private var message: String?
    @FocusState private var readFocused: Bool
    private let shuffleDuration: TimeInterval = 2

    var body: some View {
        GeometryReader { geometry in
            let wallWidth = geometry.size.width * 0.64
            let panelInset = min(52, geometry.size.width * 0.028)
            let elementSpacing = min(26, geometry.size.height * 0.025)
            let artworkWidth = max(1, min(geometry.size.width - wallWidth - 2 * panelInset, geometry.size.height * 0.52))
            HStack(spacing: 0) {
                ZStack {
                    Color(red: 0.045, green: 0.055, blue: 0.075)
                    if !tiles.isEmpty {
                        posterWall(size: CGSize(width: wallWidth, height: geometry.size.height))
                    }
                }
                .frame(width: wallWidth)
                .clipped()
                .accessibilityHidden(true)

                VStack(spacing: elementSpacing) {
                    VStack(spacing: elementSpacing) {
                        wordmark
                        Text("PUNK ROULETTE")
                            .font(.system(size: 28, weight: .semibold))
                            .tracking(2.4)
                            .accessibilityLabel("Punk Roulette")
                            .accessibilityAddTraits(.isHeader)
                    }
                    if let picked {
                        result(picked, artworkWidth: artworkWidth, spacing: elementSpacing)
                            .transition(reduceMotion ? .identity : .scale(scale: 0.96).combined(with: .opacity))
                    } else {
                        Spacer(minLength: 12)
                        if completedSpin == spin {
                            Text("Add a comic you haven’t started to My Library or Watchlist to play.")
                                .foregroundStyle(.secondary)
                        } else if wallStarted != nil {
                            Text("Shuffling…").foregroundStyle(.secondary)
                        } else {
                            ProgressView("Finding unread comics…")
                        }
                    }
                    Spacer(minLength: 8)
                }
                .multilineTextAlignment(.center)
                .padding(.horizontal, panelInset)
                .padding(.top, min(64, geometry.size.height * 0.06))
                .padding(.bottom, min(48, geometry.size.height * 0.045))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(red: 0.08, green: 0.10, blue: 0.14))
            }
        }
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
        .toolbar(.hidden, for: .navigationBar)
        .task(id: tiles.map(\.id)) { await loadArtwork() }
        .alert("Unable to start comic", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) { message = nil }
        } message: { Text(message ?? "") }
        .onDisappear { roulettePlayer?.stop(); roulettePlayer = nil }
        .task(id: spin) {
            let currentSpin = spin
            guard completedSpin != currentSpin else {
                logoFlash = false
                return
            }
            await deal(currentSpin)
        }
    }

    private var wordmark: some View {
        TVWordmark()
            .frame(width: 215, height: 52)
            .brightness(logoFlash ? 0.45 : 0)
            .shadow(color: Color.red.opacity(logoFlash ? 0.9 : 0), radius: 20)
            .scaleEffect(logoFlash ? 1.07 : 1)
            .accessibilityHidden(true)
    }

    private func posterWall(size: CGSize) -> some View {
        let entries = tiles
        let winnerIndex = winningTileIndex
        let moving = wallStarted != nil && picked == nil && !reduceMotion
        let width = max(1, size.width / 4.5)
        let spacing: CGFloat = 14
        let pitch = width * 1.5 + spacing
        let rowsOnEitherSide = Int(ceil((size.height + size.width * 0.2) / (2 * pitch))) + 1

        return TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !moving)) { timeline in
            let progress = wallProgress(at: timeline.date, moving: moving)
            ZStack {
                ForEach(0..<7, id: \.self) { column in
                    let direction = column.isMultiple(of: 2) ? -1 : 1
                    let travel = direction * (12 + column % 3)
                    let stagger: CGFloat = column.isMultiple(of: 2) ? 0.5 : 0
                    let cursor = CGFloat(travel) * progress + stagger
                    let centerRow = Int(floor(cursor))

                    ForEach((centerRow - rowsOnEitherSide)...(centerRow + rowsOnEitherSide), id: \.self) { row in
                        let index = winnerIndex + row - travel + (column - 3) * 5
                        let entry = entries[(index % entries.count + entries.count) % entries.count]
                        let selected = picked != nil && column == 3 && row == travel
                        let muted = picked != nil && !selected
                        poster(entry, width: width)
                            .saturation(muted ? 0 : 1)
                            .overlay {
                                RoundedRectangle(cornerRadius: 12)
                                    .strokeBorder(Color.red, lineWidth: selected ? 5 : 0)
                            }
                            .opacity(muted ? 0.56 : 1)
                            .position(x: size.width / 2 + CGFloat(column - 3) * (width + spacing),
                                      y: size.height / 2 + (CGFloat(row) - cursor) * pitch)
                    }
                }
            }
            .frame(width: size.width, height: size.height)
            .rotationEffect(.degrees(-11))
        }
    }

    private func wallProgress(at date: Date, moving: Bool) -> CGFloat {
        guard moving, let wallStarted else { return 1 }
        let elapsed = CGFloat(min(1, max(0, date.timeIntervalSince(wallStarted) / shuffleDuration)))
        let brakeStart: CGFloat = 0.60
        let distanceAtBrake: CGFloat = 0.75
        if elapsed <= brakeStart { return elapsed / brakeStart * distanceAtBrake }
        let brakingTime = (elapsed - brakeStart) / (1 - brakeStart)
        let remaining = 1 - brakingTime
        return 1 - (1 - distanceAtBrake) * remaining * remaining * remaining * remaining
    }

    @MainActor private func loadArtwork() async {
        let ids = Set(tiles.map(\.id))
        artwork = artwork.filter { ids.contains($0.key) }
        await withTaskGroup(of: (String, UIImage?).self) { group in
            for comic in tiles where artwork[comic.id] == nil {
                group.addTask { [source, revision] in
                    let image = await TVCoverCache.shared.image(source: source, path: comic.cover,
                                                               comicID: comic.id, revision: revision, pixels: 530)
                    return (comic.id, image)
                }
            }
            for await (id, image) in group {
                guard !Task.isCancelled else { return }
                if let image { artwork[id] = image }
            }
        }
    }

    private func poster(_ comic: TVComic, width: CGFloat) -> some View {
        ZStack {
            if let image = artwork[comic.id] {
                Image(uiImage: image).resizable().interpolation(.high).scaledToFill()
            } else {
                Color.white.opacity(0.12)
                Text(comic.title).font(TVType.caption).multilineTextAlignment(.center).lineLimit(4).padding(12)
            }
        }
        .frame(width: width, height: width * 1.5)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func result(_ comic: TVComic, artworkWidth: CGFloat, spacing: CGFloat) -> some View {
        let profile = collection.profiles?[comic.id]
        let year = PanelPunkMetron.year(comic.title).map { String($0) }
        let facts = [profile?.publisher, year, profile?.genreLabels.first].compactMap { $0 }.joined(separator: "   ·   ")
        return VStack(spacing: spacing) {
            poster(comic, width: min(238, artworkWidth * 0.42)).shadow(radius: 18)
            TVLogoTitle(title: comic.title, comicID: comic.id).frame(maxWidth: artworkWidth, maxHeight: 120)
            if !facts.isEmpty { Text(facts).font(TVType.poster).lineLimit(1).minimumScaleFactor(0.72) }
            if let credits = profile?.credits { Text(credits).font(TVType.metadata).lineLimit(2).foregroundStyle(.secondary) }
            HStack(spacing: 18) {
                Button { starting = true } label: {
                    Label(starting ? "Opening…" : "Read", systemImage: "book")
                }.buttonStyle(TVActionStyle(primary: true)).focused($readFocused)
                NavigationLink(value: comic) { Text("Details") }.buttonStyle(TVActionStyle())
            }
            Button {
                picked = nil
                wallStarted = nil
                logoFlash = false
                spin = UUID()
            } label: {
                Label("Try Again", systemImage: "shuffle")
            }.buttonStyle(TVActionStyle())
        }
        .disabled(starting)
        .task(id: comic.id) { readFocused = true }
        .task(id: starting) {
            guard starting else { return }
            defer { starting = false }
            do {
                let issues = try await source.issues(comic.remoteID, path: comic.path)
                guard !Task.isCancelled else { return }
                guard let first = issues.tvReadingOrder.first else {
                    message = "This comic has no issues available."
                    return
                }
                await open(comic, first)
            } catch { if !Task.isCancelled { message = error.localizedDescription } }
        }
    }

    @MainActor private func deal(_ currentSpin: UUID) async {
        var next = deck
        guard let winner = next.draw(candidates) else {
            tiles = []
            completedSpin = currentSpin
            return
        }
        let others = candidates.filter { $0.id != winner.id }
        let posters = others.filter { $0.cover != nil }.shuffled()
        let fallbacks = others.filter { $0.cover == nil }.shuffled()
        var wall = Array((posters + fallbacks).prefix(17))
        winningTileIndex = Int.random(in: 0...wall.count)
        wall.insert(winner, at: winningTileIndex)
        tiles = wall
        if !reduceMotion && candidates.count > 1 {
            roulettePlayer?.stop()
            if let url = Bundle.main.url(forResource: "11 Punck", withExtension: "wav"),
               let player = try? AVAudioPlayer(contentsOf: url) {
                roulettePlayer = player
                if rouletteSound { player.prepareToPlay(); player.play() }
            }
            wallStarted = Date()
            do { try await Task.sleep(for: .seconds(shuffleDuration)) } catch { roulettePlayer?.stop(); return }
        }

        guard !Task.isCancelled else { return }
        deck = next
        completedSpin = currentSpin
        wallStarted = nil
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            picked = winner
            logoFlash = !reduceMotion
        }
        if logoFlash {
            do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
            withAnimation(.easeOut(duration: 0.32)) { logoFlash = false }
        }
    }
}
