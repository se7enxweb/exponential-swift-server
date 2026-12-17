// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

/// Makes the rendered rich text the site sends (`RichText.html`) safe to put into a page.
///
/// An allowlist, not a filter: only the elements and attributes listed below are written, and every attribute value
/// is decoded and written again escaped. Scripts, styles, frames, objects, forms and SVG are dropped with their
/// content; event handlers (`on*`), `style` and `class` never pass; a link or image address must be http, https,
/// mailto, tel or relative (`javascript:`, `data:` and `vbscript:` are dropped, however they are encoded). Other
/// elements are left out and their text is kept. Comments are dropped. Links get `rel="noopener noreferrer"` (links
/// to other hosts also `nofollow`); `target` is never kept. Images get `loading="lazy"`.
public struct HTMLSanitizer: Sendable {
    /// Turns a link address of the site into one of this server (or returns it unchanged).
    public var rewriteLink: @Sendable (String) -> String

    public init(rewriteLink: @escaping @Sendable (String) -> String = { $0 }) {
        self.rewriteLink = rewriteLink
    }

    static let allowedElements: Set<String> = [
        "a", "abbr", "b", "blockquote", "br", "caption", "cite", "code", "dd", "del", "div", "dl", "dt", "em",
        "figcaption", "figure", "h1", "h2", "h3", "h4", "h5", "h6", "hr", "i", "img", "ins", "kbd", "li", "mark",
        "ol", "p", "pre", "q", "s", "small", "span", "strong", "sub", "sup", "table", "tbody", "td", "tfoot", "th",
        "thead", "tr", "u", "ul",
    ]

    /// Elements dropped together with everything inside them.
    static let droppedWithContent: Set<String> = [
        "script", "style", "iframe", "frame", "frameset", "object", "embed", "applet", "template", "noscript",
        "svg", "math", "textarea", "select", "button", "form", "title", "head", "xml", "noembed", "noframes",
        "plaintext", "xmp",
    ]

    static let voidElements: Set<String> = ["br", "hr", "img"]

    static let allowedAttributes: [String: Set<String>] = [
        "*": ["title", "lang", "dir"],
        "a": ["href", "name", "id"],
        "img": ["src", "alt", "width", "height"],
        "td": ["colspan", "rowspan", "headers"],
        "th": ["colspan", "rowspan", "headers", "scope"],
        "ol": ["start", "reversed", "type"],
        "abbr": ["title"],
        "q": ["cite"],
        "blockquote": ["cite"],
    ]

    static let urlAttributes: Set<String> = ["href", "src", "cite"]

    public func sanitize(_ html: String) -> String {
        var output = ""
        output.reserveCapacity(html.utf8.count)
        let chars = Array(html.unicodeScalars)
        var index = 0
        var openStack: [String] = []

        while index < chars.count {
            let char = chars[index]
            if char != "<" {
                // Text: copied, with any > escaped (a < never reaches here unescaped).
                if char == ">" { output += "&gt;" } else { output.unicodeScalars.append(char) }
                index += 1
                continue
            }
            // A comment, a declaration or a processing instruction: dropped.
            if index + 1 < chars.count, chars[index + 1] == "!" || chars[index + 1] == "?" {
                if Self.hasPrefix(chars, at: index, "<!--") {
                    index = Self.find(chars, "-->", from: index + 4).map { $0 + 3 } ?? chars.count
                } else {
                    index = Self.find(chars, ">", from: index + 2).map { $0 + 1 } ?? chars.count
                }
                continue
            }
            guard let tag = Self.parseTag(chars, at: index) else {
                output += "&lt;"
                index += 1
                continue
            }
            index = tag.end

            if Self.droppedWithContent.contains(tag.name) {
                if !tag.closing && !tag.selfClosing {
                    index = Self.skipElement(chars, named: tag.name, from: index)
                }
                continue
            }
            guard Self.allowedElements.contains(tag.name) else { continue }

            if tag.closing {
                if let position = openStack.lastIndex(of: tag.name) {
                    for name in openStack[position...].reversed() {
                        output += "</\(name)>"
                    }
                    openStack.removeSubrange(position...)
                }
                continue
            }

            output += "<" + tag.name + attributes(of: tag) + ">"
            if !Self.voidElements.contains(tag.name) && !tag.selfClosing {
                openStack.append(tag.name)
            }
        }
        for name in openStack.reversed() {
            output += "</\(name)>"
        }
        return output
    }

    private func attributes(of tag: Tag) -> String {
        let allowed = (Self.allowedAttributes[tag.name] ?? []).union(Self.allowedAttributes["*"]!)
        var result = ""
        var seen = Set<String>()
        var external = false
        var hasHref = false
        for (name, rawValue) in tag.attributes where allowed.contains(name) && !seen.contains(name) {
            seen.insert(name)
            var value = Self.decodeEntities(rawValue)
            if Self.urlAttributes.contains(name) {
                guard let safe = Self.safeURL(value) else { continue }
                value = name == "href" ? rewriteLink(safe) : safe
                if name == "href" { hasHref = true }
                if name == "href", value.lowercased().hasPrefix("http://") || value.lowercased().hasPrefix("https://") {
                    external = true
                }
            }
            if ["width", "height", "colspan", "rowspan", "start"].contains(name),
               !value.isEmpty, !value.allSatisfy(\.isNumber) {
                continue
            }
            result += " \(name)=\"\(Self.escapeAttribute(value))\""
        }
        if tag.name == "a" && hasHref {
            result += external ? " rel=\"noopener noreferrer nofollow\"" : " rel=\"noopener noreferrer\""
        }
        if tag.name == "img" {
            result += " loading=\"lazy\" decoding=\"async\""
        }
        return result
    }

    // MARK: Addresses

    /// The address if it is http, https, mailto, tel or relative; nil otherwise.
    static func safeURL(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        // Browsers ignore control characters and whitespace inside a scheme ("java\tscript:").
        let compact = String(String.UnicodeScalarView(trimmed.unicodeScalars.filter {
            $0.value > 0x20 && $0.value != 0x7F
        })).lowercased()
        if let colon = compact.firstIndex(of: ":") {
            let beforeColon = compact[..<colon]
            // A colon after the first /, ? or # belongs to the path, the query or the fragment.
            if !beforeColon.contains(where: { $0 == "/" || $0 == "?" || $0 == "#" }) {
                guard ["http", "https", "mailto", "tel"].contains(String(beforeColon)) else { return nil }
            }
        }
        if compact.hasPrefix("//") { return nil }
        if compact.hasPrefix("\\") || compact.hasPrefix("/\\") { return nil }
        return trimmed
    }

    // MARK: Tags

    struct Tag {
        var name: String
        var closing: Bool
        var selfClosing: Bool
        var attributes: [(String, String)]
        var end: Int
    }

    static func parseTag(_ chars: [Unicode.Scalar], at start: Int) -> Tag? {
        var i = start + 1
        var closing = false
        if i < chars.count, chars[i] == "/" {
            closing = true
            i += 1
        }
        guard i < chars.count, chars[i].properties.isAlphabetic, chars[i].isASCII else { return nil }
        var name = ""
        while i < chars.count, !isSpace(chars[i]), chars[i] != ">", chars[i] != "/" {
            name.unicodeScalars.append(chars[i])
            i += 1
        }
        var attributes: [(String, String)] = []
        var selfClosing = false
        while i < chars.count {
            while i < chars.count, isSpace(chars[i]) { i += 1 }
            guard i < chars.count else { break }
            if chars[i] == ">" {
                i += 1
                return Tag(name: name.lowercased(), closing: closing, selfClosing: selfClosing, attributes: attributes, end: i)
            }
            if chars[i] == "/" {
                selfClosing = true
                i += 1
                continue
            }
            selfClosing = false
            var attrName = ""
            while i < chars.count, !isSpace(chars[i]), chars[i] != "=", chars[i] != ">", chars[i] != "/" {
                attrName.unicodeScalars.append(chars[i])
                i += 1
            }
            if attrName.isEmpty {
                i += 1
                continue
            }
            while i < chars.count, isSpace(chars[i]) { i += 1 }
            var value = ""
            if i < chars.count, chars[i] == "=" {
                i += 1
                while i < chars.count, isSpace(chars[i]) { i += 1 }
                if i < chars.count, chars[i] == "\"" || chars[i] == "'" {
                    let quote = chars[i]
                    i += 1
                    while i < chars.count, chars[i] != quote {
                        value.unicodeScalars.append(chars[i])
                        i += 1
                    }
                    i += 1
                } else {
                    while i < chars.count, !isSpace(chars[i]), chars[i] != ">" {
                        value.unicodeScalars.append(chars[i])
                        i += 1
                    }
                }
            }
            attributes.append((attrName.lowercased(), value))
        }
        // An unterminated tag: everything to the end is dropped.
        return Tag(name: name.lowercased(), closing: closing, selfClosing: selfClosing, attributes: attributes, end: chars.count)
    }

    /// The position after the end tag of `name` (case-insensitive), or the end of the input.
    static func skipElement(_ chars: [Unicode.Scalar], named name: String, from start: Int) -> Int {
        var i = start
        while let open = find(chars, "<", from: i) {
            if let tag = parseTag(chars, at: open), tag.closing, tag.name == name {
                return tag.end
            }
            i = open + 1
        }
        return chars.count
    }

    static func isSpace(_ c: Unicode.Scalar) -> Bool {
        c == " " || c == "\t" || c == "\n" || c == "\r" || c == "\u{0C}"
    }

    static func hasPrefix(_ chars: [Unicode.Scalar], at index: Int, _ prefix: String) -> Bool {
        let scalars = Array(prefix.unicodeScalars)
        guard index + scalars.count <= chars.count else { return false }
        return Array(chars[index..<(index + scalars.count)]) == scalars
    }

    static func find(_ chars: [Unicode.Scalar], _ needle: String, from start: Int) -> Int? {
        let scalars = Array(needle.unicodeScalars)
        guard !scalars.isEmpty, start <= chars.count - scalars.count else { return nil }
        var i = start
        while i <= chars.count - scalars.count {
            if chars[i] == scalars[0], Array(chars[i..<(i + scalars.count)]) == scalars { return i }
            i += 1
        }
        return nil
    }

    // MARK: Entities

    static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}", "colon": ":",
        "tab": "\t", "newline": "\n", "sol": "/", "lpar": "(", "rpar": ")",
    ]

    /// Decodes numeric and the common named character references (enough to see through an encoded scheme).
    static func decodeEntities(_ value: String) -> String {
        guard value.contains("&") else { return value }
        var result = ""
        var rest = Substring(value)
        while let amp = rest.firstIndex(of: "&") {
            result += rest[..<amp]
            let afterAmp = rest.index(after: amp)
            var end = afterAmp
            var length = 0
            while end < rest.endIndex, rest[end] != ";", length < 12, rest[end].isLetter || rest[end].isNumber || rest[end] == "#" {
                end = rest.index(after: end)
                length += 1
            }
            let name = String(rest[afterAmp..<end])
            var decoded: String?
            if name.hasPrefix("#x") || name.hasPrefix("#X") {
                decoded = UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            } else if name.hasPrefix("#") {
                decoded = UInt32(name.dropFirst(), radix: 10).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            } else {
                decoded = namedEntities[name.lowercased()]
            }
            if let decoded, !name.isEmpty {
                result += decoded
                rest = end < rest.endIndex && rest[end] == ";" ? rest[rest.index(after: end)...] : rest[end...]
            } else {
                result += "&"
                rest = rest[afterAmp...]
            }
        }
        result += rest
        return result
    }

    static func escapeAttribute(_ value: String) -> String {
        var result = ""
        for char in value.unicodeScalars {
            switch char {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            case "'": result += "&#39;"
            default: result.unicodeScalars.append(char)
            }
        }
        return result
    }

    /// Escapes text for HTML (used for plain text the pages build themselves).
    public static func escapeText(_ value: String) -> String { escapeAttribute(value) }
}
