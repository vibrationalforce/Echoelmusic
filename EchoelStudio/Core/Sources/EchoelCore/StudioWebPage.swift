import Foundation

/// A text-only preview. All results, including resolved links, are untrusted data.
/// This type never loads resources, renders markup or executes instructions.
public struct StudioWebPage: Sendable {
    public let title: String
    public let summary: String
    public let text: String
    public let links: [String]
    public let issues: [String]
    public let prices: [String]
    public let licenses: [String]

    private enum Invalid: Error { case input }

    public static func read(_ text: String, mime: String, source: URL) throws -> StudioWebPage {
        guard text.utf8.count <= 256 * 1024, !text.utf8.contains(0),
              mime.utf8.count <= 256, source.absoluteString.utf8.count <= 2048 else {
            throw Invalid.input
        }
        let type = String(mime.prefix { $0 != ";" }).trimmingCharacters(in: .whitespaces).lowercased()
        var page = Draft()
        if type == "text/html" || type == "application/xhtml+xml" {
            page.html(text, source: source)
        } else if type == "application/json" || type.hasSuffix("+json") {
            guard let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
                throw Invalid.input
            }
            page.repository(object, source: source)
        } else if ["text/plain", "text/markdown", "text/x-markdown"].contains(type) {
            page.body = text
        } else {
            throw Invalid.input
        }
        var preview = ""
        let lines = page.body.split(whereSeparator: \.isNewline)
        for line in lines {
            let clean = plain(String(line))
            if clean.isEmpty { continue }
            if !preview.isEmpty { preview += "\n" }
            preview += clean
        }
        // Analyse full lines before clipping, so a compound licence cannot be
        // shortened to a different expression at the display boundary.
        for line in preview.split(separator: "\n") where page.licenses.count < 4 {
            guard let mark = line.range(of: "SPDX-License-Identifier:", options: .caseInsensitive) else { continue }
            var value = line[mark.upperBound...].trimmingCharacters(in: .whitespaces)
            if value.hasSuffix("*/") { value.removeLast(2) }
            page.license(value)
        }
        if preview.unicodeScalars.count > 32_000 {
            page.issues.append("Lesetext auf 32.000 Zeichen gekürzt")
        }
        let excerpt = clip(preview, 32_000)
        let title = page.title.isEmpty ? (source.host ?? "Web") : page.title
        return StudioWebPage(title: clip(title, 240),
                             summary: clip(page.description.isEmpty ? excerpt : page.description, 480),
                             text: excerpt, links: page.links, issues: page.issues,
                             prices: try offers(preview), licenses: page.licenses)
    }

    private static func clip(_ value: String, _ limit: Int) -> String {
        String(value.unicodeScalars.prefix(limit))
    }

    private static func plain(_ value: String) -> String {
        var result = ""
        var separating = false
        for scalar in value.unicodeScalars {
            if CharacterSet.controlCharacters.contains(scalar) || scalar.properties.isWhitespace {
                separating = !result.isEmpty
            } else {
                if separating { result += " " }
                result.unicodeScalars.append(scalar)
                separating = false
            }
        }
        return result
    }

    /// The pattern has fixed bounds on every repetition. Never compare prices
    /// across periods. Retain line boundaries so unrelated blocks cannot supply
    /// a currency, amount or billing cycle to one another.
    private static func offers(_ input: String) throws -> [String] {
        let amount = #"([0-9]{1,7}(?:[.,][0-9]{1,2})?)"#
        let unit = #"(EUR|USD|GBP|CHF|€|£|\$)"#
        let pattern = #"(?<![\p{L}\d.,+/-])(?<!\d[ '’])(?:"# + unit + " ?" + amount
            + "|" + amount + " ?" + unit + #")(?![\p{L}\d]|[.,]\d|[ '’]\d)"#
        let re = try NSRegularExpression(pattern: pattern, options: .caseInsensitive)
        let source = input as NSString
        var results: [String] = []
        var cursor = 0
        while cursor < source.length, results.count < 18,
              let hit = re.firstMatch(in: input, options: .withTransparentBounds,
                                      range: NSRange(location: cursor, length: source.length - cursor)) {
            cursor = NSMaxRange(hit.range)
            let prefix = hit.range(at: 1).location != NSNotFound
            let raw = source.substring(with: hit.range(at: prefix ? 1 : 4)).uppercased()
            let digits = source.substring(with: hit.range(at: prefix ? 2 : 3))
            let currency = ["€": "EUR", "£": "GBP", "$": "$ (Währung offen)"][raw] ?? raw
            let number = digits.replacingOccurrences(of: ",", with: ".")
            let tail = source.substring(with: NSRange(location: cursor, length: min(32, source.length - cursor)))
                .lowercased().trimmingCharacters(in: .whitespaces)
            let period: String
            if tail.range(of: #"^(?:/|per |pro ) ?(?:mon(?:at|th)?|mo)\b"#, options: .regularExpression) != nil {
                period = "Monat"
            } else if tail.range(of: #"^(?:/|per |pro ) ?(?:jahr|year|yr)\b"#, options: .regularExpression) != nil {
                period = "Jahr"
            } else if tail.hasPrefix("einmalig") || tail.hasPrefix("one-time") {
                period = "einmalig"
            } else { period = "Zeitraum offen" }
            results.append("\(currency) \(number) / \(period)")
        }
        return results
    }

    private struct Draft {
        var title = "", description = "", body = ""
        var links: [String] = [], issues: [String] = [], licenses: [String] = []

        mutating func license(_ raw: String) {
            let value = StudioWebPage.plain(raw)
            let warning = "Lizenzangabe am Original prüfen"
            if !value.isEmpty, value.utf8.count <= 120,
               !["NOASSERTION", "NONE", "UNLICENSED", "UNKNOWN", "NULL"].contains(value.uppercased()),
               value.utf8.allSatisfy({ StudioWebPage.isName($0) || [32, 40, 41, 43, 46].contains($0) }) {
                if !licenses.contains(value) { licenses.append(value) }
            } else if !issues.contains(warning) { issues.append(warning) }
        }

        mutating func repository(_ data: [String: Any], source: URL) {
            title = StudioWebPage.plain(data["full_name"] as? String ?? data["name"] as? String ?? data["title"] as? String ?? "")
            description = StudioWebPage.plain(data["description"] as? String ?? "")
            let info = data["license"] as? [String: Any]
            let spdx = info?["spdx_id"] as? String ?? data["spdx_id"] as? String ?? data["license"] as? String
            if let spdx { license(spdx) }
            if licenses.isEmpty, data["full_name"] != nil || data["license"] != nil {
                issues.append("Lizenzangabe offen")
            }
            if data["archived"] as? Bool == true { issues.append("Archiviertes Projekt") }
            if source.host?.lowercased() == "api.github.com", source.path.hasPrefix("/repos/"),
               source.path.lowercased() != "/repos/" + title.lowercased() {
                issues.append("Projektname weicht von der Quelle ab")
            }
            body = [title, description, data["version"] as? String ?? ""].joined(separator: "\n")
        }

        /// One pass over UTF-8 bytes. Quoted '>' and hidden raw text do not
        /// introduce tags, even when a script contains literal HTML.
        mutating func html(_ value: String, source: URL) {
            let b = Array(value.utf8)
            var cursor = 0, titles = 0, headings = 0, missingAlt = 0
            var inTitle = false, inHeading = false, hasHeading = false
            var canonical: String?
            var linkBase: URL? = source
            var sawBase = false
            var hidden: String?
            while cursor < b.count {
                if b[cursor] != 60 {
                    let start = cursor
                    while cursor < b.count && b[cursor] != 60 { cursor += 1 }
                    if hidden != nil { continue }
                    let chunk = StudioWebPage.entities(String(decoding: b[start..<cursor], as: UTF8.self))
                    if inTitle {
                        if titles == 1 { title += chunk }
                    } else {
                        if inHeading && !StudioWebPage.plain(chunk).isEmpty { hasHeading = true }
                        body += chunk
                    }
                    continue
                }
                cursor += 1
                if hidden != nil, !b[cursor...].starts(with: [47]) { continue }
                if hidden == nil, b[cursor...].starts(with: [33, 45, 45]) {
                    cursor += 3
                    while cursor < b.count && !b[cursor...].starts(with: [45, 45, 62]) { cursor += 1 }
                    cursor += 3
                    continue
                }
                if cursor < b.count && !StudioWebPage.isName(b[cursor]) && ![47, 33, 63].contains(b[cursor]) {
                    body += "<"
                    continue
                }
                let closing = cursor < b.count && b[cursor] == 47
                if closing { cursor += 1 }
                let start = cursor
                while cursor < b.count && StudioWebPage.isName(b[cursor]) { cursor += 1 }
                let tag = String(decoding: b[start..<cursor], as: UTF8.self).lowercased()
                if let hidden {
                    // A closing prefix such as </script_extra> is still raw script text.
                    guard tag == hidden, cursor < b.count,
                          b[cursor] <= 32 || b[cursor] == 47 || b[cursor] == 62 else { continue }
                }
                let attrStart = cursor
                var quote: UInt8 = 0
                while cursor < b.count {
                    let byte = b[cursor]
                    if quote != 0 {
                        if byte == quote { quote = 0 }
                    } else if byte == 34 || byte == 39 { quote = byte }
                    else if byte == 62 { break }
                    cursor += 1
                }
                guard cursor < b.count else { issues.append("Unvollständiges HTML"); break }
                let attributes = b[attrStart..<cursor]
                cursor += 1
                if ["address", "article", "aside", "blockquote", "br", "div", "footer", "form",
                    "h1", "h2", "h3", "h4", "h5", "h6", "header", "hr", "li", "main", "nav",
                    "p", "pre", "section", "table", "td", "th", "tr"].contains(tag) {
                    body += "\n"
                }
                if closing {
                    if tag == hidden { hidden = nil }
                    if tag == "title" { inTitle = false }
                    if tag == "h1" { inHeading = false }
                    continue
                }
                switch tag {
                case "script", "style", "template", "iframe", "svg", "noscript", "object", "textarea":
                    hidden = tag
                case "title": titles += 1; inTitle = true
                case "h1": headings += 1; inHeading = true
                case "meta", "link", "img", "a", "base":
                    let a = Self.attributes(attributes)
                    if tag == "base", !sawBase, let raw = a["href"] {
                        sawBase = true
                        linkBase = Self.link(raw, source: source).flatMap { URL(string: $0) }
                        if linkBase == nil { issues.append("Unsichere oder unbekannte Basis für relative Links") }
                        continue
                    }
                    let label = a["name"]?.lowercased()
                    if tag == "img" && a["alt"] == nil { missingAlt += 1 }
                    if tag == "meta", let content = a["content"] {
                        if label == "description" { description = StudioWebPage.plain(content) }
                        if label == "robots", content.lowercased().split(whereSeparator: { $0 == "," || $0.isWhitespace })
                            .contains(where: { $0 == "noindex" || $0 == "none" }),
                           !issues.contains("Indexierung deaktiviert") { issues.append("Indexierung deaktiviert") }
                    }
                    if let href = a["href"], (tag == "link" || (tag == "a" && links.count < 50)),
                       let address = Self.link(href, source: linkBase) {
                        if tag == "link", a["rel"]?.lowercased() == "canonical" { canonical = address }
                        if tag == "a", !links.contains(address) { links.append(address) }
                    }
                default: break
                }
            }
            title = StudioWebPage.plain(title)
            if titles != 1 || title.isEmpty { issues.append("Seitentitel fehlt oder mehrfach") }
            if headings != 1 || !hasHeading { issues.append("Hauptüberschrift prüfen") }
            if description.isEmpty { issues.append("Beschreibung fehlt") }
            if let canonical {
                if canonical != source.absoluteString { issues.append("Abweichende kanonische URL") }
            } else { issues.append("Kanonische URL fehlt oder gesperrt") }
            if missingAlt != 0 { issues.append("\(missingAlt) Bilder ohne alt-Attribut") }
        }

        private static func attributes(_ input: ArraySlice<UInt8>) -> [String: String] {
            var fields: [String: String] = [:]
            var i = input.startIndex
            let end = input.endIndex
            while i < end {
                guard StudioWebPage.isName(input[i]) else { i += 1; continue }
                let start = i
                while i < end && StudioWebPage.isName(input[i]) { i += 1 }
                let key = String(decoding: input[start..<i], as: UTF8.self).lowercased()
                while i < end && input[i] <= 32 { i += 1 }
                var value = ""
                if i < end && input[i] == 61 {
                    i += 1
                    while i < end && input[i] <= 32 { i += 1 }
                    let quote: UInt8 = i < end && (input[i] == 39 || input[i] == 34) ? input[i] : 0
                    if quote != 0 { i += 1 }
                    let begin = i
                    while i < end && (quote == 0 ? input[i] > 32 : input[i] != quote) { i += 1 }
                    value = String(decoding: input[begin..<i], as: UTF8.self)
                    if quote != 0 && i < end { i += 1 }
                }
                if ["href", "rel", "content", "name", "alt"].contains(key), fields[key] == nil {
                    fields[key] = StudioWebPage.entities(value)
                }
            }
            return fields
        }

        private static func link(_ raw: String, source: URL?) -> String? {
            guard !raw.isEmpty, raw.utf8.count <= 2048,
                  raw.utf8.allSatisfy({ StudioWebPage.isName($0) || [46, 47, 58, 95, 126].contains($0) }),
                  let url = URL(string: raw, relativeTo: source)?.absoluteURL,
                  let checked = StudioReadSource(url.absoluteString) else { return nil }
            return checked.url.absoluteString
        }
    }

    private static func isName(_ c: UInt8) -> Bool {
        (65...90).contains(c) || (97...122).contains(c) || (48...57).contains(c) || c == 45
    }

    private static func entities(_ input: String) -> String {
        guard input.utf8.contains(38) else { return input }
        var value = input
        for (symbol, decoded) in [("&nbsp;", " "), ("&euro;", "€"), ("&pound;", "£"), ("&quot;", "\""),
                                  ("&#39;", "'"), ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")] {
            value = value.replacingOccurrences(of: symbol, with: decoded)
        }
        return value
    }
}
