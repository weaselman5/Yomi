import Foundation
import SwiftUI

struct PanelPunkEisnerAward: Codable, Hashable, Sendable {
    enum Category: String, Codable, CaseIterable, Identifiable, Sendable {
        case continuing = "Best Continuing Series"
        case limited = "Best Limited Series"
        case newSeries = "Best New Series"
        case album = "Best Graphic Album"
        case newAlbum = "Best Graphic Album — New"
        case reprint = "Best Graphic Album — Reprint"
        case memoir = "Best Graphic Memoir"

        var id: String { rawValue }
    }

    let year: Int
    let category: Category

    var caption: String { "\(year) · \(category.rawValue)" }

    var sourceURL: URL? {
        let decade = year / 10 * 10
        let slug = decade >= 2010 ? "past-recipenties" : "past-recipients"
        return URL(string: "https://www.comic-con.org/awards/eisner-awards/past-recipients/\(slug)-\(decade)s/")
    }
}

@MainActor enum PanelPunkEisners {
    static let title = "Eisner Awards"

    // Work-level winners checked against Comic-Con's official past-recipient lists.
    static var comics: [PanelPunkExternalComic] {
        let essentials = Dictionary(uniqueKeysWithValues: PanelPunkDiscovery.essentials.map { ($0.title, $0) })
        let adaptations = Dictionary(uniqueKeysWithValues: PanelPunkAdaptations.curated.map { ($0.title, $0) })
        return [
            winner("Lunar New Year Love Story", 2024, "First Second", "14570438", [award(2025, .newAlbum)]),
            winner("Feeding Ghosts", 2024, "MCD", "15279423", [award(2025, .memoir)]),
            winner("Absolute Wonder Woman", 2024, "DC Comics", "15108588", [award(2025, .newSeries)]),
            winner("Ducks: Two Years in the Oil Sands", 2022, "Drawn & Quarterly", "12554333", [award(2023, .memoir)]),
            winner("The Human Target", 2021, "DC Comics", "12953452", [award(2023, .limited)]),
            winner("Monsters", 2021, "Fantagraphics", "10831859", [award(2022, .newAlbum)]),
            winner("The Nice House on the Lake", 2021, "DC Black Label", "12705638", [award(2022, .newSeries)]),
            winner("Giant Days", 2015, "BOOM! Box", "9395952", [award(2019, .continuing)]),
            winner("Monstress", 2015, "Image Comics", nil, [award(2018, .continuing)]),
            winner("My Favorite Thing Is Monsters", 2017, "Fantagraphics", "8263418", [award(2018, .newAlbum)]),
            winner("Saga", 2012, "Image Comics", nil, [award(2017, .continuing), award(2015, .continuing),
                   award(2014, .continuing), award(2013, .continuing), award(2013, .newSeries)]),
            winner("Paper Girls", 2015, "Image Comics", "10456615", [award(2016, .newSeries)]),
            winner("Daytripper", nil, "Vertigo", "6927903", [award(2011, .limited)]),
            winner("All-Star Superman", nil, "DC Comics", "11956378", [award(2009, .continuing), award(2007, .continuing), award(2006, .newSeries)]),
            winner("Exit Wounds", 2007, "Drawn & Quarterly", "945160", [award(2008, .newAlbum)]),
            winner("The Umbrella Academy", 2007, "Dark Horse Comics", nil, [award(2008, .limited)]),
            winner("Y: The Last Man", 2002, "Vertigo", "12293475", [award(2008, .continuing)]),
            winner("American Born Chinese", 2006, "First Second", nil, [award(2007, .newAlbum)]),
            winner("Black Hole", 1995, "Pantheon", "226975", [award(2006, .reprint)]),
            winner("DC: The New Frontier", 2004, "DC Comics", "15271587", [award(2005, .limited)]),
            winner("Blankets", 2003, "Top Shelf Productions", "940324", [award(2004, .newAlbum)]),
            winner("Watchmen", 1986, "DC Comics", nil, [award(1988, .album), award(1988, .newSeries)])
        ].map { entry in
            var comic = entry
            comic.cover = comic.cover ?? essentials[comic.title]?.cover ?? adaptations[comic.title]?.cover
            return comic
        }
    }

    private static func award(_ year: Int, _ category: PanelPunkEisnerAward.Category) -> PanelPunkEisnerAward {
        PanelPunkEisnerAward(year: year, category: category)
    }

    private static func winner(_ title: String, _ year: Int?, _ publisher: String, _ coverID: String?,
                               _ awards: [PanelPunkEisnerAward]) -> PanelPunkExternalComic {
        PanelPunkExternalComic(id: "eisner:\(title)", title: title, year: year,
                              cover: coverID.flatMap { URL(string: "https://covers.openlibrary.org/b/id/\($0)-M.jpg?default=false") },
                              publisher: publisher, eisnerAwards: awards)
    }

    static func filtered(_ comics: [PanelPunkExternalComic], category: PanelPunkEisnerAward.Category?,
                         year: Int?, query: String) -> [PanelPunkExternalComic] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return comics.compactMap { comic in
            guard term.isEmpty || comic.title.localizedCaseInsensitiveContains(term) else { return nil }
            let awards = (comic.eisnerAwards ?? []).filter {
                (category == nil || $0.category == category) && (year == nil || $0.year == year)
            }
            guard !awards.isEmpty else { return nil }
            var result = comic
            result.eisnerAwards = awards
            return result
        }
    }
}

struct PanelPunkEisnersView: View {
    private let comics = PanelPunkEisners.comics
    @State private var category: PanelPunkEisnerAward.Category?
    @State private var year: Int?
    @State private var query = ""

    private var results: [PanelPunkExternalComic] {
        PanelPunkEisners.filtered(comics, category: category, year: year, query: query)
    }

    var body: some View {
        PanelPunkEditorialCatalog(title: PanelPunkEisners.title, icon: "trophy", comics: results) {
            filters
        } footer: {
            emptyState
        }
    }

    private var filters: some View {
        let years = Set(comics.flatMap { ($0.eisnerAwards ?? []).map(\.year) }).sorted(by: >)
        return VStack(alignment: .leading, spacing: 8) {
            TextField("Search award-winning comics", text: $query).textFieldStyle(.roundedBorder)
            HStack {
                Picker("Award category", selection: $category) {
                    Text("All categories").tag(nil as PanelPunkEisnerAward.Category?)
                    ForEach(PanelPunkEisnerAward.Category.allCases) { choice in
                        Text(choice.rawValue).tag(Optional(choice))
                    }
                }.pickerStyle(.menu)
                Picker("Award year", selection: $year) {
                    Text("All years").tag(nil as Int?)
                    ForEach(years, id: \.self) { choice in
                        Text(String(choice)).tag(Optional(choice))
                    }
                }.pickerStyle(.menu)
            }.tint(.primary)
        }
    }

    @ViewBuilder private var emptyState: some View {
        if results.isEmpty {
            ContentUnavailableView("No winners found", systemImage: "trophy",
                                   description: Text("Try a different title, category, or year."))
        }
    }
}
