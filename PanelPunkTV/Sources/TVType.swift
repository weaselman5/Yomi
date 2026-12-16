import SwiftUI

// Shared tvOS measurements from StreamPunk's TVDesignSystem and PunkHomeWordmark.
enum TVType {
    static let brand = Font.system(size: 25, weight: .black)
    static let heading = Font.system(size: 40, weight: .semibold)
    static let section = Font.system(size: 34, weight: .semibold)
    static let title = Font.system(size: 29, weight: .medium)
    static let hero = Font.system(size: 48, weight: .black)
    static let eyebrow = Font.system(size: 20, weight: .semibold)
    static let action = Font.system(size: 26, weight: .semibold)
    static let poster = Font.system(size: 25, weight: .medium)
    static let caption = Font.system(size: 25, weight: .semibold)
    static let metadata = Font.system(size: 23)
    static let synopsis = Font.system(size: 27)
}

extension TVProfile {
    var credits: String? {
        let names = [writer.map { "Writer · " + $0 }, artist.map { "Artist · " + $0 }].compactMap { $0 }
        return names.isEmpty ? nil : names.joined(separator: "    ")
    }
}

extension TVComic {
    var introduction: String? {
        if libraryKey == "roulette" { return "Let PanelPunk pick an unread comic from your library." }
        if libraryKey != nil { return nil }
        switch hub {
        case "Release Calendar": return "See what's coming out and browse the release schedule by week."
        case "Genres": return "Find comics in your library that share a theme."
        case "Decades": return "Browse your comics by publication decade."
        case "Publishers": return "Explore your library by publisher."
        case "Key Issues": return "Find first appearances and turning points in a series."
        case "Essentials": return "Explore a selection of essential comics."
        case "Eisner Awards": return "Discover award-winning comics and their creators."
        case "Writers": return "Find other comics by the writers you follow."
        case "Artists": return "Browse your collection by artist."
        case "Collections": return "Open the categories in your library."
        case "From Page to Screen": return "Find the comics behind movies and TV shows."
        case "Historical Comics": return "Search the Grand Comics Database by series."
        case "All Discovery": return "Browse issues, creators, teams and story arcs."
        default: return external?.summary
        }
    }
}
