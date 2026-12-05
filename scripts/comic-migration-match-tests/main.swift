import Foundation

func check(_ title: String, _ names: [String], _ expected: Int?) {
    let actual = ComicMigrationMatch(title).bestIndex(in: names)
    precondition(actual == expected, "\(title) against \(names): expected \(String(describing: expected)), got \(String(describing: actual))")
}

check("Houses of the Unholy", ["Houses of the Unholy - 2024"], 0)
check("Houses of the Unholy (2024)", ["Houses of the Unholy — 2023", "Houses of the Unholy-2024"], 1)
check("Houses of the Unholy", ["Houses of the Unholy - 2023", "Houses of the Unholy - 2024"], nil)
check("Houses of the Unholy [2024]", ["Houses of the Unholy", "Houses of the Unholy - 2023"], nil)
check("Houses of the Unholy - 2024", ["Houses of the Unholy (2024)", "Houses of the Unholy - 2024"], nil)
check("Spider-Man 2099", ["Spider Man - 2015", "Spider Man 2099 - 2015"], 1)
check("Batman: Year One", ["Batman - 1987", "Batman — Year One - (1987)"], 1)
check("Hero (Deluxe Edition)", ["Hero - 2024"], nil)
check("Hero’s Return", ["Heros Return - 2020"], 0)
precondition(ComicMigrationMatch("Lone-Hero — 2020").queries == ["Lone-Hero", "lone hero"])
precondition(ComicMigrationMatch("Lone Hero").queries == ["Lone Hero"])
print("11 comic migration checks passed")
