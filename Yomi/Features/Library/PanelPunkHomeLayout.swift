import SwiftUI

enum PanelPunkIssueLayout: String, CaseIterable, Identifiable {
    case row = "Row"
    case grid = "Grid"
    case list = "List"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .row: "rectangle.split.3x1"
        case .grid: "square.grid.2x2"
        case .list: "list.bullet"
        }
    }

    static func resolve(_ stored: String, legacyCovers: Bool) -> Self {
        Self(rawValue: stored) ?? (legacyCovers ? .grid : .list)
    }
}

struct PanelPunkIssueLayoutPreference: DynamicProperty {
    @AppStorage("ppIssueLayout") private var stored = ""
    @AppStorage("ppIssueCoverLayout") private var legacyCovers = true

    var value: PanelPunkIssueLayout {
        get { PanelPunkIssueLayout.resolve(stored, legacyCovers: legacyCovers) }
        nonmutating set { stored = newValue.rawValue }
    }

    var selection: Binding<PanelPunkIssueLayout> {
        Binding(get: { value }, set: { value = $0 })
    }
}

enum PanelPunkDetailRow: String, CaseIterable {
    case synopsis = "Synopsis"
    case notes = "Notes"
    case issues = "Issues"
    case related = "You May Also Like"
}

enum PanelPunkHomeSection: String, CaseIterable, Identifiable {
    case rows = "Home Rows"
    case discover = "Discover Cards"
    case library = "My Library Cards"
    case detail = "Comic Details"

    var id: String { rawValue }
    var title: String { self == .detail ? "Detail Rows" : rawValue }

    var defaults: [String] {
        switch self {
        case .rows: ["Resume", "Recently Added", "Daily Picks", "My Library", "Discover", "Watchlist", "New Releases", "Coming Soon", "Most Anticipated", "New Series", "Popular", "Top Rated", "Essentials", "Story Arcs", "Today's Creator"]
        case .discover: ["Sources", "Release Calendar", "Decades", "Collections", "Publishers", "Writers", "Artists", "Creators", "Genres", "Characters", "Teams", "Locations", "Imprints", "Universes", "Key Issues", "Historical Comics", "Essentials", "Story Arcs", "From Page to Screen", "Eisner Awards"]
        case .library: ["All Comics", "Reading", "Completed", "History", "New Issues", "My Upcoming Issues", "Punk Roulette", "My Favorites"]
        case .detail: PanelPunkDetailRow.allCases.map(\.rawValue)
        }
    }

    func legacySizeKey(_ item: String) -> String? {
        guard self == .rows else { return nil }
        switch item {
        case "Resume": return "ppResumeSize"
        case "Recently Added": return "ppRecentSize"
        case "Daily Picks": return "ppShuffleSize"
        case "My Library": return "ppLibrarySize"
        case "Discover": return "ppDiscoverSize"
        default: return nil
        }
    }
}

struct PanelPunkLayoutItem: Codable, Identifiable {
    let id: String
    var visible = true
    var size: Int?
}

struct PanelPunkHomeLayout: RawRepresentable {
    static let key = "ppHomeLayout"
    private var sections: [String: [PanelPunkLayoutItem]] = [:]

    init() {}
    init?(rawValue: String) {
        if !rawValue.isEmpty {
            guard let decoded = try? JSONDecoder().decode([String: [PanelPunkLayoutItem]].self, from: Data(rawValue.utf8)) else { return nil }
            sections = decoded
        }
    }

    var rawValue: String {
        guard let data = try? JSONEncoder().encode(sections) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    subscript(section: PanelPunkHomeSection) -> [PanelPunkLayoutItem] {
        get {
            var seen = Set<String>()
            let stored = (sections[section.rawValue] ?? []).map { item in
                if section == .rows, item.id == "Creator Spotlight" {
                    return PanelPunkLayoutItem(id: "Today's Creator", visible: item.visible, size: item.size)
                }
                return item
            }.filter { section.defaults.contains($0.id) && seen.insert($0.id).inserted }
            // The previous editor only persisted the recommendation row. Place that saved
            // preference in its default position without treating it as a reorder.
            if section == .detail, stored.count == 1, stored.first?.id == PanelPunkDetailRow.related.rawValue {
                return section.defaults.map { id in
                    stored.first { $0.id == id } ?? PanelPunkLayoutItem(id: id)
                }
            }
            return stored + section.defaults.filter { !seen.contains($0) }.map { PanelPunkLayoutItem(id: $0) }
        }
        set { sections[section.rawValue] = newValue }
    }

    func size(_ item: PanelPunkLayoutItem, in section: PanelPunkHomeSection, fallback: Int = 1) -> Int {
        if let size = item.size { return size }
        if let key = section.legacySizeKey(item.id) { return UserDefaults.standard.object(forKey: key) as? Int ?? fallback }
        return fallback
    }

    mutating func restore(_ section: PanelPunkHomeSection) {
        sections[section.rawValue] = nil
        for item in section.defaults {
            if let key = section.legacySizeKey(item) { UserDefaults.standard.removeObject(forKey: key) }
        }
    }
}

struct PanelPunkLayoutEditor: View {
    let section: PanelPunkHomeSection
    @AppStorage(PanelPunkHomeLayout.key) private var layout = PanelPunkHomeLayout()
    @AppStorage("ppResumeStyle") private var resumeStyle = "Storyboard"
    @AppStorage("ppResumeBackground") private var resumeBackground = "Shelf Band"

    var body: some View {
        List {
            Section {
                ForEach(layout[section]) { item in
                    VStack(alignment: .leading) {
                        Toggle(item.id, isOn: binding(item, \.visible, default: true))
                        if section == .rows && item.id == "Resume" {
                            Picker("Resume Style", selection: $resumeStyle) {
                                Text("Storyboard").tag("Storyboard")
                                Text("Circles").tag("Circles")
                            }.pickerStyle(.menu)
                            Picker("Resume Background", selection: $resumeBackground) {
                                Text("Shelf Band").tag("Shelf Band")
                                Text("Integrated").tag("Integrated")
                            }.pickerStyle(.menu)
                            Text("Choose the original comic storyboard or a compact row of circular reading previews.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if section != .detail || item.id == PanelPunkDetailRow.related.rawValue {
                            Picker("Size", selection: sizeBinding(item)) {
                                Text("Compact").tag(0)
                                Text("Standard").tag(1)
                                Text("Large").tag(2)
                                if layout.size(item, in: section) == 3 { Text("Extra Large").tag(3) }
                            }
                            .pickerStyle(.menu)
                        }
                    }
                }
                .onMove { source, target in
                    var items = layout[section]
                    items.move(fromOffsets: source, toOffset: target)
                    layout[section] = items
                }
            }
            Button("Restore Defaults") {
                layout.restore(section)
                if section == .rows { resumeStyle = "Storyboard"; resumeBackground = "Shelf Band" }
            }
        }
        .navigationTitle(section.title)
        .toolbar { EditButton() }
    }

    private func binding<T>(_ item: PanelPunkLayoutItem, _ key: WritableKeyPath<PanelPunkLayoutItem, T>, default fallback: T) -> Binding<T> {
        Binding {
            layout[section].first { $0.id == item.id }?[keyPath: key] ?? fallback
        } set: { value in
            update(item) { $0[keyPath: key] = value }
        }
    }

    private func sizeBinding(_ item: PanelPunkLayoutItem) -> Binding<Int> {
        Binding {
            layout.size(layout[section].first { $0.id == item.id } ?? item, in: section)
        } set: { value in
            update(item) { $0.size = value }
        }
    }

    private func update(_ item: PanelPunkLayoutItem, change: (inout PanelPunkLayoutItem) -> Void) {
        var items = layout[section]
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        change(&items[index])
        layout[section] = items
    }
}
