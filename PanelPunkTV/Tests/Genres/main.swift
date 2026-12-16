import Foundation

// Exercise the persisted format directly, including mixed tags from older TV imports.
let legacy = Data(##"{"genres":["#1 MARVEL Modern Era","30 days of night 16","Marvel"," HORROR ","horror","zombies","sci-fi","Comic"]}"##.utf8)
let profile = try JSONDecoder().decode(TVProfile.self, from: legacy)
precondition(profile.genreLabels == ["Horror", "Science Fiction"])
let saved = try JSONEncoder().encode(profile)
let restored = try JSONDecoder().decode(TVProfile.self, from: saved)
precondition(restored == profile && restored.genres.count == 8)
let unrelated = ["#3 MARVEL Modern Era", "30 Days Of Night Universe", "616 phase one: age of heroes",
                 "70s marvel 59", "90's Image 99", "Horror Comics 25", "Dark Horse Comics", "Action Lab"]
precondition(TVGenres.labels(unrelated).isEmpty)
precondition(TVGenres.labels(["DETECTIVE", "crime", "Whodunit"]) == ["Crime", "Mystery"])
precondition(TVGenres.labels(["Super-Hero", "all ages", "sci fi", "Dystopia", "superheroes"]) ==
             ["Post-Apocalyptic", "Science Fiction", "Superheroes", "Kids & Family"])
let merged = TVGenres.merged(profile.genres, ["sci-fi", "supernatural"], ["Horror", "Thriller"])
precondition(TVGenres.labels(merged) == ["Horror", "Science Fiction", "Supernatural", "Thriller"])
precondition(TVGenres.merged(merged, nil, profile.genres) == merged)
let library = [profile.genres, unrelated, ["suspense", "body horror"], ["scifi"], []]
let groups = library.enumerated().reduce(into: [String: [Int]]()) { result, entry in
    for name in TVGenres.labels(entry.element) { result[name, default: []].append(entry.offset) }
}
precondition(groups == ["Horror": [0, 2], "Science Fiction": [0, 3], "Thriller": [2]])
print("PASS TV genre filters, legacy profiles, exact aliases, deduplication and merged sources")
