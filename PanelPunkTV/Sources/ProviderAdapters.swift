import Foundation
import UIKit
import CryptoKit

enum SafeMode {
    struct Filter { let isOn: Bool }
    static var filter: Filter { Filter(isOn: UserDefaults.standard.bool(forKey: "tv.verse.safe")) }
}

enum PanelPunkVersePopularityTest {
    struct Record: Codable, Identifiable {
        enum CodingKeys: String, CodingKey { case id, name, average_rating, review_count, reviews_count, rated_issues_count, cover_url, images, start_year, publisher_name }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            func number(_ key: CodingKeys) -> Double? {
                if let value = try? c.decode(Double.self, forKey: key) { return value }
                if let value = try? c.decode(String.self, forKey: key) { return Double(value) }
                return nil
            }
            func integer(_ key: CodingKeys) -> Int? {
                if let value = try? c.decode(Int.self, forKey: key) { return value }
                if let value = try? c.decode(String.self, forKey: key) { return Int(value) }
                return nil
            }
            guard let identifier = integer(.id) else { throw DecodingError.dataCorruptedError(forKey: .id, in: c, debugDescription: "Missing numeric series ID") }
            id = identifier
            name = try? c.decode(String.self, forKey: .name)
            start_year = integer(.start_year)
            publisher_name = try? c.decode(String.self, forKey: .publisher_name)
            average_rating = number(.average_rating)
            review_count = integer(.review_count)
            reviews_count = integer(.reviews_count)
            rated_issues_count = integer(.rated_issues_count)
            cover_url = try? c.decode(String.self, forKey: .cover_url)
            images = try? c.decode(PanelPunkVerse.Images.self, forKey: .images)
        }
        let id: Int
        let name: String?
        let start_year: Int?
        let publisher_name: String?
        let average_rating: Double?
        let review_count: Int?
        let reviews_count: Int?
        let rated_issues_count: Int?
        let cover_url: String?
        let images: PanelPunkVerse.Images?
        var reviews: Int? { review_count ?? reviews_count }
        var cover: URL? { images?.url ?? cover_url.flatMap(URL.init(string:)) }
    }
}

@MainActor enum PanelPunkMetron {
    static let cacheURL = URL.cachesDirectory.appendingPathComponent("Metron.json")
    static func token() -> String { PanelPunkProviderSecrets.read("metron") }
    static func normalized(_ title: String) -> String {
        title.lowercased().replacingOccurrences(of: "[^\\p{L}\\p{N}]+", with: "", options: .regularExpression)
    }
    static func base(_ title: String) -> String {
        title.replacingOccurrences(of: "\\s*\\((?:19|20)[0-9]{2}(?:\\s*[-–]\\s*(?:(?:19|20)[0-9]{2})?)?\\)\\s*$", with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func year(_ title: String) -> Int? {
        guard let range = title.range(of: "\\((?:19|20)[0-9]{2}(?:\\s*[-–]\\s*(?:(?:19|20)[0-9]{2})?)?\\)\\s*$", options: .regularExpression) else { return nil }
        return Int(String(title[range].filter(\.isNumber).prefix(4)))
    }
    static func get<T: Codable>(_ path: String, query: [URLQueryItem], token: String, maximumWait: TimeInterval?) async throws -> T {
        var url = URLComponents(string: "https://metron.cloud/api/" + path)!
        if !query.isEmpty { url.queryItems = query }
        guard let endpoint = url.url else { throw URLError(.badURL) }
        return try await PanelPunkProviderHTTP.get("metron", url: endpoint, token: token, scheme: "Bearer", fresh: true)
    }
}

@MainActor enum PanelPunkArtwork {
    static func apiKey() -> String { PanelPunkProviderSecrets.read("cv") }
    private static var nextCV = Date.distantPast
    struct CVImage: Codable { let medium_url: String?; let super_url: String? }
    struct CVPage<T: Decodable>: Decodable { let results: [T]; let status_code: Int }
    static func cv<T: Decodable>(_ path: String, _ query: [URLQueryItem], maximumWait: TimeInterval? = nil) async throws -> [T] {
        let data = try await cvData(path, query, maximumWait: maximumWait)
        let page = try JSONDecoder().decode(CVPage<T>.self, from: data)
        guard page.status_code == 1 else { throw NSError(domain: "Comic Vine API", code: page.status_code) }
        return page.results
    }

    static func cvData(_ path: String, _ query: [URLQueryItem], maximumWait: TimeInterval? = nil) async throws -> Data {
        let deadline = maximumWait.map { Date(timeIntervalSinceNow: $0) }
        while nextCV > Date() {
            if let deadline, nextCV > deadline {
                throw NSError(domain: "Comic Vine HTTP", code: 429,
                              userInfo: [NSLocalizedDescriptionKey: "Comic Vine is cooling down. Try again shortly."])
            }
            try await Task.sleep(for: .seconds(1))
        }
        try Task.checkCancellation()
        nextCV = Date(timeIntervalSinceNow: 20)
        var url = URLComponents(string: "https://comicvine.gamespot.com/api/" + path)!
        url.queryItems = query + [.init(name: "api_key", value: apiKey()), .init(name: "format", value: "json")]
        var request = URLRequest(url: url.url!)
        request.setValue("PanelPunk/1.0", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = maximumWait ?? 35
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode == 429 {
            let retry = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init) ?? 3600
            nextCV = max(nextCV, Date(timeIntervalSinceNow: max(retry, 20)))
        }
        guard http.statusCode == 200 else { throw NSError(domain: "Comic Vine HTTP", code: http.statusCode) }
        return data
    }
    static func number(_ value: String) -> String { Double(value).map { String($0) } ?? value }
    static func imageFile(_ value: String) -> URL {
        let hash = SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
        return URL.cachesDirectory.appendingPathComponent("IssueImages/" + hash)
    }
    static func image(_ value: String) async -> UIImage? {
        guard let url = URL(string: value), url.scheme == "https",
              let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
        return UIImage(data: data)
    }
}

@MainActor enum PanelPunkLogoComics {
    static let logoMemory = NSCache<NSString, UIImage>()
    static func image(_ value: String) async -> UIImage? {
        if let image = logoMemory.object(forKey: value as NSString) { return image }
        if value.hasPrefix("local-logo:") {
            let name = String(value.dropFirst("local-logo:".count))
            guard UUID(uuidString: name) != nil else { return nil }
            guard let image = UIImage(contentsOfFile: importedDirectory.appendingPathComponent(name + ".png").path), hasVisiblePixels(image) else { return nil }
            logoMemory.setObject(image, forKey: value as NSString)
            return image
        }
        guard let url = URL(string: value), url.scheme == "https" else { return nil }
        let directory = PanelPunkArtwork.imageFile(value).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("TransparentLogos", isDirectory: true)
        let destination = directory.appendingPathComponent(PanelPunkArtwork.imageFile(value).deletingPathExtension().lastPathComponent + ".image")
        if let data = try? Data(contentsOf: destination), let image = UIImage(data: data) {
            logoMemory.setObject(image, forKey: value as NSString)
            return image
        }
        let request = URLRequest(url: url, timeoutInterval: 20)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let image = UIImage(data: data) else { return nil }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: destination, options: .atomic)
        logoMemory.setObject(image, forKey: value as NSString)
        return image
    }
    static var importedDirectory: URL {
        PanelPunkArtwork.imageFile("local").deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("ImportedLogos", isDirectory: true)
    }
    static func importLogo(_ image: UIImage) throws -> String {
        let name = UUID().uuidString
        // Normalize the extracted bitmap into a standard transparent UIKit image
        // before encoding; preserve its original colors and alpha channel.
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        format.scale = 1
        format.preferredRange = .standard
        let size = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        guard size.width > 0, size.height > 0 else { throw URLError(.cannotDecodeContentData) }
        let normalized = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        guard let data = normalized.pngData(), let decoded = UIImage(data: data),
              hasVisiblePixels(decoded) else {
            throw NSError(domain: "Logo Lab", code: 1, userInfo: [NSLocalizedDescriptionKey: "The saved logo has no visible pixels. Adjust the extraction tolerance and try again."])
        }
        try FileManager.default.createDirectory(at: importedDirectory, withIntermediateDirectories: true)
        try data.write(to: importedDirectory.appendingPathComponent(name + ".png"), options: .atomic)
        let key = "local-logo:" + name
        logoMemory.setObject(decoded, forKey: key as NSString)
        return key
    }
    static func hasVisiblePixels(_ image: UIImage) -> Bool {
        guard let cg = image.cgImage,
              let ctx = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 64, height: 64))
        guard let pixels = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return false }
        return stride(from: 3, to: 64 * 64 * 4, by: 4).contains { pixels[$0] > 16 }
    }
    static func qualified(_ name: String, year: String?) -> String {
        guard let year, Int(year) != nil, titleParts(name).1 == nil else { return name }
        return name + " (" + year + ")"
    }
    static func alias(_ name: String) -> String {
        guard let range = name.range(of: " by ", options: .caseInsensitive) else { return name }
        let suffix = String(name[range.upperBound...])
        guard suffix.contains("&") || suffix.localizedCaseInsensitiveContains(" and ") else { return name }
        let title = String(name[..<range.lowerBound])
        return qualified(title, year: titleParts(name).1.map { String($0) })
    }
    static var cached: [String: String] = UserDefaults.standard.dictionary(forKey: "ppLogoURLs.v3") as? [String: String] ?? [:]
    static var overrides: [String: String] = UserDefaults.standard.dictionary(forKey: "ppLogoOverrides") as? [String: String] ?? [:]
    static var candidateURLs: [String: [String: String]] = [:]
    static var misses: [String: Date] = [:]
    static func titleParts(_ value: String) -> (String, Int?) {
        let pattern = #"\s*\((\d{4})(?:\s*[-–]\s*\d{0,4})?\)"#
        let regex = try? NSRegularExpression(pattern: pattern)
        let range = NSRange(value.startIndex..., in: value)
        let year = regex?.firstMatch(in: value, range: range).flatMap { Range($0.range(at: 1), in: value) }.flatMap { Int(value[$0]) }
        let clean = regex?.stringByReplacingMatches(in: value, range: range, withTemplate: "") ?? value
        return (PanelPunkMetron.normalized(clean), year)
    }
    static func score(_ filename: String, name: String) -> Int? {
        let stem = (String(filename.dropFirst(5)) as NSString).deletingPathExtension
        let (base, year) = titleParts(name)
        let (file, fileYear) = titleParts(stem)
        guard !base.isEmpty else { return nil }
        if let requestedYear = year, let candidateYear = fileYear, requestedYear != candidateYear {
            return nil
        }
        let explicit = [base + "logo", "logo" + base, base + "logowide", "logo" + base + "wide"]
        var numbered = false
        for number in 1...9 {
            let suffix = String(number)
            if file == "logo" + base + suffix || file == base + "logo" + suffix {
                numbered = true
                break
            }
        }
        let isExplicit = explicit.contains(file)
        guard file == base || isExplicit || numbered else { return nil }
        let matchScore: Int
        if isExplicit { matchScore = 30 }
        else if numbered { matchScore = 25 }
        else { matchScore = 10 }
        let yearBonus = (year != nil && year == fileYear) ? 100 : 0
        return matchScore + yearBonus
    }
    static var busy = false
    static var diagnostics: [String: String] = [:]
    static var filenames: [String: [String]] = [:]
    static var attempts = Set<String>()
    static var failures = Set<String>()
    static func logo(_ name: String, force: Bool = false, variant: String = "default", comicID: String? = nil, provider: String = "Logo Comics") async -> UIImage? {
        let baseKey = PanelPunkMetron.normalized(name)
        let key = variant == "default" ? baseKey : baseKey + ":" + variant
        guard !key.isEmpty else { return nil }
        attempts.insert(key)
        if !force, let comicID, let url = overrides["comic:" + comicID], let image = await PanelPunkLogoComics.image(url) { return image }
        if !force, let url = overrides[baseKey], let image = await PanelPunkLogoComics.image(url) { return image }
        if force { misses.removeValue(forKey: key); cached.removeValue(forKey: key) }
        diagnostics[key] = "Searching file namespace…"
        if let url = cached[key] { if let image = await PanelPunkLogoComics.image(url) { diagnostics[key] = "Cached logo: " + url; return image }; cached.removeValue(forKey: key) }
        guard misses[key].map({ Date().timeIntervalSince($0) < 86400 }) != true else { return nil }
        while busy {
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return nil }
        }
        if let url = cached[key] { let image = await PanelPunkLogoComics.image(url); diagnostics[key] = image == nil ? "Cached URL image failed" : "Cached logo loaded"; return image }
        guard !Task.isCancelled else { return nil }
        busy = true
        defer { busy = false }
        do {
            let endpoint: String
            switch provider {
            case "Wikimedia Commons": endpoint = "https://commons.wikimedia.org/w/api.php"
            case "Logopedia": endpoint = "https://logos.fandom.com/api.php"
            default: endpoint = "https://logocomics.fandom.com/api.php"
            }
            var components = URLComponents(string: endpoint)!
            components.queryItems = [
                .init(name: "action", value: "query"), .init(name: "generator", value: "search"),
                .init(name: "gsrsearch", value: alias(name) + " logo"), .init(name: "gsrnamespace", value: "6"),
                .init(name: "gsrlimit", value: "50"), .init(name: "prop", value: "imageinfo"),
                .init(name: "iiprop", value: "url"), .init(name: "iiurlwidth", value: "800"),
                .init(name: "format", value: "json")
            ]
            guard let url = components.url else { return nil }
            var request = URLRequest(url: url, timeoutInterval: 25)
            request.setValue("PanelPunk/1.0 (comic logo metadata client)", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { diagnostics[key] = "Search HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)"; failures.insert(key); return nil }
            struct Info: Decodable { let url: String; let thumburl: String? }
            struct Page: Decodable { let title: String; let imageinfo: [Info]? }
            struct Query: Decodable { let pages: [String: Page]? }
            struct APIError: Decodable { let code: String; let info: String }
            struct Result: Decodable { let query: Query?; let error: APIError? }
            let result = try JSONDecoder().decode(Result.self, from: data)
            if let error = result.error { diagnostics[key] = error.code + ": " + error.info; failures.insert(key); return nil }
            let pages = result.query?.pages ?? [:]
            filenames[key] = pages.values.map(\.title).sorted()
            candidateURLs[key] = Dictionary(pages.values.compactMap { page -> (String, String)? in
                guard let info = page.imageinfo?.first else { return nil }
                return (page.title, info.thumburl ?? info.url)
            }, uniquingKeysWith: { first, _ in first })
            if provider != "Logo Comics" {
                diagnostics[key] = provider + ": " + String(pages.count) + " files returned. Select a candidate to preview."
                return nil
            }
            let ranked = pages.values.compactMap { page -> (Page, Int)? in
                if let exact = score(page.title, name: name) { return (page, exact + 20) }
                guard let alternative = score(page.title, name: alias(name)) else { return nil }
                return (page, alternative)
            }.sorted { $0.1 == $1.1 ? $0.0.title < $1.0.title : $0.1 > $1.1 }
            guard let best = ranked.first else { diagnostics[key] = "\(pages.count) files returned; no title matches"; misses[key] = Date(); return nil }
            let chosen = ranked.filter { $0.1 == best.1 }.map { $0.0 }
            guard chosen.count == 1, let info = chosen.first?.imageinfo?.first else { diagnostics[key] = "Multiple equally ranked logos; select a file manually"; misses[key] = Date(); return nil }
            let value = info.thumburl ?? info.url
            guard value.hasPrefix("https://"), let image = await PanelPunkLogoComics.image(value) else { diagnostics[key] = "Matched filename, but image download or decode failed"; failures.insert(key); return nil }
            diagnostics[key] = "Matched and decoded: " + (chosen.first?.title ?? name) + "\nProvider: Logo Comics Wiki\nURL: " + value
            failures.remove(key)
            cached[key] = value
            UserDefaults.standard.set(cached, forKey: "ppLogoURLs.v3")
            return image
        } catch { diagnostics[key] = error.localizedDescription; failures.insert(key); return nil }
    }
    static func test() async throws -> Int {
        var components = URLComponents(string: "https://logocomics.fandom.com/api.php")!
        components.queryItems = [
            .init(name: "action", value: "query"),
            .init(name: "list", value: "categorymembers"),
            .init(name: "cmtitle", value: "Category:Publisher Logos"),
            .init(name: "cmlimit", value: "10"),
            .init(name: "format", value: "json")
        ]
        guard let url = components.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url, timeoutInterval: 25)
        request.setValue("PanelPunk/1.0 (comic logo metadata client)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw NSError(domain: "Logo Comics", code: (response as? HTTPURLResponse)?.statusCode ?? 0, userInfo: [NSLocalizedDescriptionKey: "Logo Comics HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)"])
        }
        struct Member: Decodable { let title: String }
        struct Query: Decodable { let categorymembers: [Member] }
        struct Result: Decodable { let query: Query }
        return try JSONDecoder().decode(Result.self, from: data).query.categorymembers.count
    }
}
