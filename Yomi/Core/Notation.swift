import Foundation

// MARK: - Notation
//
// Formatters for metadata text (chapters, progress, reading time, dates).
// S138 "calm" design: plain sentence-case text in the system font — no catalog
// caps ("CH. 042", "STATUS // ONGOING"); see RESEARCH §26.

nonisolated enum Notation {

    // MARK: - Chapter

    /// "Chapter 42" / "Chapter 42.5". No thousands separator: in Spanish, chapter 1175 read "Chapter 1.175" (S144).
    static func chapter(_ number: Double) -> String {
        String(localized: "Chapter \(number.formatted(.number.grouping(.never).precision(.fractionLength(0...1))))")
    }

    /// A source's chapter name for display: bare "Ch. 31" / "31" / "chapter 31" become "Chapter 31"; real
    /// titles ("Chapter 702 - The Sect") are left as the source wrote them.
    static func chapterTitle(_ name: String, number: Double?) -> String {
        guard let number,
              name.trimmingCharacters(in: .whitespaces).wholeMatch(of: bareChapterName) != nil else { return name }
        return chapter(number)
    }

    /// Built once: a regex literal inside the function was rebuilt for every chapter row on every render (S144 trace).
    nonisolated(unsafe) private static let bareChapterName = /(?i)(ch(apter)?\.?\s*)?\d+(\.\d+)?/

    /// Decode entities in source text without treating angle-bracketed titles as HTML.
    static func plainText(_ text: String) -> String {
        guard text.contains("&") else { return text }
        return text.replacing(/&(#(?:[xX][0-9a-fA-F]+|[0-9]+)|[A-Za-z][A-Za-z0-9]+);/) { match in
            let entity = String(match.1)
            if entity.hasPrefix("#") {
                let digits = entity.dropFirst()
                let hex = digits.first == "x" || digits.first == "X"
                let number = UInt32(hex ? digits.dropFirst() : digits, radix: hex ? 16 : 10)
                if let number, number != 0, let scalar = Unicode.Scalar(number) {
                    return String(scalar)
                }
            }
            return namedEntities[entity] ?? String(match.0)
        }
    }

    private static let namedEntities: [String: String] = [
        "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "amp": "&",
        "nbsp": " ", "ensp": " ", "emsp": " ", "thinsp": " ",
        "ndash": "–", "mdash": "—", "hellip": "…", "lsquo": "‘", "rsquo": "’",
        "ldquo": "“", "rdquo": "”", "sbquo": "‚", "bdquo": "„",
        "laquo": "«", "raquo": "»", "lsaquo": "‹", "rsaquo": "›",
        "bull": "•", "middot": "·", "copy": "©", "reg": "®", "trade": "™",
        "euro": "€", "pound": "£", "cent": "¢", "yen": "¥",
        "deg": "°", "times": "×", "divide": "÷", "minus": "−",
        "eacute": "é", "Eacute": "É", "egrave": "è", "Egrave": "È",
        "ecirc": "ê", "euml": "ë", "aacute": "á", "Aacute": "Á",
        "agrave": "à", "acirc": "â", "auml": "ä", "Auml": "Ä",
        "atilde": "ã", "aring": "å", "aelig": "æ", "AElig": "Æ",
        "ccedil": "ç", "Ccedil": "Ç", "iacute": "í", "igrave": "ì",
        "icirc": "î", "iuml": "ï", "ntilde": "ñ", "Ntilde": "Ñ",
        "oacute": "ó", "ograve": "ò", "ocirc": "ô", "ouml": "ö", "Ouml": "Ö",
        "otilde": "õ", "oslash": "ø", "oelig": "œ", "OElig": "Œ",
        "uacute": "ú", "ugrave": "ù", "ucirc": "û", "uuml": "ü", "Uuml": "Ü",
        "szlig": "ß", "yacute": "ý", "yuml": "ÿ", "iexcl": "¡", "iquest": "¿",
        "frac12": "½", "frac14": "¼", "frac34": "¾", "shy": "\u{00AD}"
    ]

    /// Synopsis-only formatting: decode nested entities before removing real markup,
    /// preserve paragraphs and link labels, and leave non-HTML angle-bracket text alone.
    static func synopsisText(_ text: String) -> String {
        var out = text
        for _ in 0..<4 {
            let decoded = plainText(out)
            if decoded == out { break }
            out = decoded
        }
        out = out.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\u{202F}", with: " ")
        // Remove non-content elements before stripping the remaining formatting.
        out = out.replacingOccurrences(of: #"(?is)<!--.*?-->|<(script|style|head)\b[^>]*>.*?</\1\s*>"#,
                                       with: "", options: .regularExpression)
        let attributes = #"(?=\s|/?>)(?:[^>"']|"[^"]*"|'[^']*')*>"#
        func replacingTags(_ tags: String, with replacement: String) {
            out = out.replacingOccurrences(of: "(?i)</?(?:" + tags + ")" + attributes,
                                           with: replacement, options: .regularExpression)
        }
        replacingTags("p|div|section|article|blockquote|h[1-6]|ul|ol|dl|pre|hr|table", with: "\n\n")
        replacingTags("br|tr|dt|dd", with: "\n")
        out = out.replacingOccurrences(of: "(?i)<li" + attributes, with: "\n• ", options: .regularExpression)
        out = out.replacingOccurrences(of: "(?i)</li" + attributes, with: "\n", options: .regularExpression)
        replacingTags("td|th", with: " ")
        replacingTags("a|abbr|acronym|address|area|aside|audio|b|bdi|bdo|big|button|caption|center|cite|code|col|colgroup|data|del|details|dfn|dialog|em|embed|figcaption|figure|font|footer|form|header|html|body|i|iframe|img|input|ins|kbd|label|legend|link|main|mark|meta|nav|nobr|object|option|picture|q|rp|rt|ruby|s|samp|small|source|span|strike|strong|sub|summary|sup|tbody|tfoot|thead|time|title|tt|u|var|video|wbr", with: "")
        return out.replacingOccurrences(of: #"[ \t]+\n|\n[ \t]+"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// "Chapter 25: 5th Cycle's Dawn" / "Ch. 25" → "Chapter 25" — short enough to share a line with a
    /// percentage (Continue shelf, History). Names without a leading number stay as they are.
    static func shortChapter(_ name: String) -> String {
        if let match = name.firstMatch(of: /^(Chapter|Ch\.?)\s*([\d.]+)/.ignoresCase()) {
            return Double(match.output.2).map(chapter) ?? String(match.output.0)
        }
        return name
    }

    /// "Chapter 42 · read to 68%" — in-progress chapter, for History rows.
    static func chapterReadTo(chapter: Double, fraction: Double) -> String {
        String(localized: "\(Notation.chapter(chapter)) · read to \(Notation.progress(fraction))")
    }

    // MARK: - Progress

    /// "68%" — accent is applied at the call site, not here.
    static func progress(_ fraction: Double) -> String {
        "\(Int((fraction * 100).rounded()))%"
    }

    // MARK: - Reading time

    /// "12h 40m" for ≥60 min; "45m" for <60 min; "" for 0.
    static func readingTime(seconds: Int) -> String {
        guard seconds > 0 else { return "" }
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        if hours > 0 {
            return "\(hours)h \(minutes)m"
        } else {
            return "\(max(1, minutes))m"
        }
    }

    /// Short form: "12h" only.
    static func readingTimeShort(seconds: Int) -> String {
        guard seconds > 0 else { return "" }
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        return hours > 0 ? "\(hours)h" : "\(max(1, minutes))m"
    }

    // MARK: - Chapter + progress compound (for Continue hero)

    /// "Chapter 42 · 68% · 12h 40m"
    static func chapterProgress(chapter: Double, fraction: Double, seconds: Int) -> String {
        var parts: [String] = [Notation.chapter(chapter), Notation.progress(fraction)]
        let time = Notation.readingTime(seconds: seconds)
        if !time.isEmpty { parts.append(time) }
        return parts.joined(separator: " · ")
    }

    // MARK: - Page position (manga reader chrome)

    /// "Chapter 42 · 12/48"
    static func pagePosition(chapter: Double, page: Int, total: Int) -> String {
        "\(Notation.chapter(chapter)) · \(page)/\(total)"
    }

    // MARK: - Status

    /// "Ongoing" — capitalized status word; the usual words are translated, anything else a source sends is shown as is.
    static func status(_ raw: String) -> String {
        switch raw.lowercased() {
        case "ongoing": String(localized: "Ongoing")
        case "completed": String(localized: "Completed")
        case "hiatus", "on hiatus": String(localized: "On hiatus")
        case "cancelled", "canceled": String(localized: "Cancelled")
        case "unknown": String(localized: "Unknown")
        default: raw.prefix(1).uppercased() + raw.dropFirst().lowercased()
        }
    }

    // MARK: - History timestamp (adaptive)

    /// "14:20"/"2:20 PM" today and yesterday (the row already sits under a "Yesterday" header — S141),
    /// "Mon" within the last week, "Jul 28"/"28 Jul" otherwise — for History rows. `use24Hour`/`dayFirst` default to the app's original hardcoded format
    /// (24-hour clock, month-before-day) so existing callers are unaffected.
    /// nil `use24Hour` / `dayFirst` = follow the iPhone's own settings (S142 default).
    static func historyTimestamp(_ date: Date, use24Hour: Bool? = nil, dayFirst: Bool? = nil) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) || cal.isDateInYesterday(date) {
            return time(date, use24Hour: use24Hour)
        }
        let days = cal.dateComponents(
            [.day],
            from: cal.startOfDay(for: date),
            to: cal.startOfDay(for: Date())
        ).day ?? 0
        if days < 7 {
            return date.formatted(.dateTime.weekday(.abbreviated))
        }
        guard let dayFirst else { return date.formatted(.dateTime.day().month(.abbreviated)) }
        let f = DateFormatter(); f.dateFormat = dayFirst ? "d MMM" : "MMM d"
        return f.string(from: date)
    }

    /// A time of day in the user's chosen clock, or the iPhone's when they haven't chosen.
    static func time(_ date: Date, use24Hour: Bool?) -> String {
        guard let use24Hour else { return date.formatted(date: .omitted, time: .shortened) }
        let f = DateFormatter(); f.dateFormat = use24Hour ? "HH:mm" : "h:mm a"
        return f.string(from: date)
    }

    // MARK: - Date group label (History / Updates section headers)

    /// Localized — grouping keys and headers are the same strings, so both come from here.
    static let dateGroupOrder = [String(localized: "Today"), String(localized: "Yesterday"),
                                 String(localized: "This week"), String(localized: "This month"),
                                 String(localized: "Earlier")]

    /// "Today" / "Yesterday" / "This week" / "This month" / "Earlier" bucket label.
    static func dateGroupLabel(for date: Date?, calendar: Calendar = .current, now: Date = Date()) -> String {
        guard let date else { return dateGroupOrder[4] }
        if calendar.isDateInToday(date) { return dateGroupOrder[0] }
        if calendar.isDateInYesterday(date) { return dateGroupOrder[1] }
        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: date),
            to: calendar.startOfDay(for: now)
        ).day ?? 0
        if days < 7  { return dateGroupOrder[2] }
        if days < 30 { return dateGroupOrder[3] }
        return dateGroupOrder[4]
    }
}
