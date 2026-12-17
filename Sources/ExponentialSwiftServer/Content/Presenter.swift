// SPDX-License-Identifier: GPL-2.0-or-later

import ExponentialClient
import Foundation

// The values the templates and the JSON end points show: small, flat, Encodable, and already safe (rich text is
// sanitized, addresses point at this server where the site's own pages are meant).

public struct ImageView: Encodable, Sendable, Equatable {
    public var url: String
    public var alt: String
    public var width: Int?
    public var height: Int?
}

public struct LinkView: Encodable, Sendable, Equatable {
    public var name: String
    public var href: String
}

public struct ItemSummary: Encodable, Sendable {
    public var locationId: Int
    public var contentId: Int
    public var name: String
    public var classIdentifier: String
    public var className: String
    /// The address on this server.
    public var href: String
    /// The address on the site itself.
    public var siteURL: String
    public var published: Date
    public var publishedText: String
    public var image: ImageView?
    public var intro: String?
}

public struct FieldView: Encodable, Sendable {
    /// richtext, image or relations.
    public var kind: String
    public var identifier: String
    public var html: String?
    public var image: ImageView?
    public var links: [LinkView]?
}

public struct Pagination: Encodable, Sendable {
    public var page: Int
    public var pages: Int
    public var total: Int
    public var prev: String?
    public var next: String?
}

public struct ContentPageView: Encodable, Sendable {
    public var item: ItemSummary
    public var fields: [FieldView]
    public var breadcrumbs: [LinkView]
    public var children: [ItemSummary]
    public var pagination: Pagination
    public var metaDescription: String?
}

public struct SearchView: Encodable, Sendable {
    public var query: String
    public var items: [ItemSummary]
    public var pagination: Pagination
}

/// Turns the client's `Content` into the values above.
public struct Presenter: Sendable {
    public let settings: Settings
    public let sanitizer: HTMLSanitizer

    /// First path segments this server answers itself; content whose URL alias starts with one is linked by id.
    public static let reservedPrefixes: Set<String> = [
        "l", "search", "about", "bff", "healthz", "readyz", "hooks", "css", "brand.css", "favicon.ico", "robots.txt",
    ]

    public init(settings: Settings) {
        self.settings = settings
        let base = settings.baseURL
        sanitizer = HTMLSanitizer(rewriteLink: { href in Presenter.localHref(forSiteURL: href, base: base) ?? href })
    }

    // MARK: Addresses

    /// The address on this server of a location: its URL alias, or /l/<id>.
    public func href(locationId: Int, urlAlias: String?) -> String {
        if locationId == settings.rootLocationId { return "/" }
        if let alias = urlAlias?.trimmingCharacters(in: CharacterSet(charactersIn: "/")), !alias.isEmpty,
           let first = alias.split(separator: "/").first, !Self.reservedPrefixes.contains(first.lowercased()) {
            return "/" + alias
        }
        return "/l/\(locationId)"
    }

    /// A link of the rich text that points at the site, as a path on this server; nil when it points elsewhere.
    static func localHref(forSiteURL href: String, base: String) -> String? {
        let lowered = href.lowercased()
        let baseLowered = base.lowercased()
        guard lowered == baseLowered || lowered.hasPrefix(baseLowered + "/") || lowered.hasPrefix(baseLowered + "?")
            || lowered.hasPrefix(baseLowered + "#") else { return nil }
        let rest = String(href.dropFirst(base.count))
        if rest.isEmpty { return "/" }
        if rest.hasPrefix("/") {
            let path = rest.split(separator: "/", maxSplits: 1).first.map(String.init) ?? ""
            // Files of the site (images, downloads) stay on the site.
            if ["var", "design", "extension", "share", "content", "user", "api"].contains(path.lowercased()) { return nil }
            if Self.reservedPrefixes.contains(path.lowercased()) { return nil }
        }
        return rest.hasPrefix("/") ? rest : "/" + rest
    }

    // MARK: Values

    public func summary(_ content: Content) -> ItemSummary {
        ItemSummary(
            locationId: content.location.id,
            contentId: content.id,
            name: content.name,
            classIdentifier: content.classIdentifier,
            className: content.className,
            href: href(locationId: content.location.id, urlAlias: content.location.urlAlias),
            siteURL: content.url,
            published: content.published,
            publishedText: Self.dateText(content.published),
            image: summaryImage(content),
            intro: intro(content)
        )
    }

    static let teaserImageOrder = ["teaser_image", "image", "main_image", "photo", "thumbnail"]
    static let introOrder = [
        "teaser_intro", "intro", "full_intro", "short_intro", "short_description", "summary", "description", "body",
    ]
    static let fieldOrder = [
        "image", "intro", "full_intro", "short_intro", "short_description", "description", "summary", "body",
        "authors", "author", "related_content", "files", "gallery",
    ]

    func summaryImage(_ content: Content) -> ImageView? {
        for key in Self.teaserImageOrder {
            if let value = content.fields[key], let image = image(value) { return image }
        }
        for key in content.fields.keys.sorted() {
            if let image = image(content.fields[key]!) { return image }
        }
        return nil
    }

    func intro(_ content: Content) -> String? {
        for key in Self.introOrder {
            if case let .dictionary(rich)? = content.fields[key], case let .string(text)? = rich["text"] {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return Self.excerpt(trimmed, 220) }
            }
        }
        return nil
    }

    /// The fields worth showing, in the order of the class definition when the site shows it, otherwise in a
    /// sensible order: images, rich text and relations. Teaser fields and metadata are left out.
    public func fields(_ content: Content, classOrder: [String]?) -> [FieldView] {
        let keys = content.fields.keys.filter { !$0.hasPrefix("teaser_") && $0 != "metadata" }
        let ordered: [String]
        if let classOrder {
            ordered = classOrder.filter(keys.contains) + keys.filter { !classOrder.contains($0) }.sorted()
        } else {
            ordered = Self.fieldOrder.filter(keys.contains) + keys.filter { !Self.fieldOrder.contains($0) }.sorted()
        }
        var result: [FieldView] = []
        for key in ordered {
            guard let value = content.fields[key] else { continue }
            if let image = image(value) {
                result.append(FieldView(kind: "image", identifier: key, image: image))
            } else if case let .dictionary(rich) = value, case let .string(html)? = rich["html"] {
                let safe = sanitizer.sanitize(html).trimmingCharacters(in: .whitespacesAndNewlines)
                if !safe.isEmpty {
                    result.append(FieldView(kind: "richtext", identifier: key, html: safe))
                }
            } else if let links = relations(value), !links.isEmpty {
                result.append(FieldView(kind: "relations", identifier: key, links: links))
            }
        }
        return result
    }

    public func metaDescription(_ content: Content) -> String? {
        if case let .dictionary(meta)? = content.fields["metadata"], case let .string(text)? = meta["description"],
           !text.isEmpty {
            return text
        }
        return intro(content)
    }

    /// An image field value (an object with variations), with the preferred alias when it is there.
    func image(_ value: JSONValue) -> ImageView? {
        guard case let .dictionary(image) = value, case .array(let variations)? = image["variations"] else { return nil }
        var url: String?
        var width: Int?
        var height: Int?
        if case let .string(original)? = image["url"] {
            url = original
            width = Self.int(image["width"])
            height = Self.int(image["height"])
        }
        if let alias = settings.preferredImageAlias {
            for case let .dictionary(variation) in variations {
                if case .string(alias)? = variation["alias"], case let .string(variationURL)? = variation["url"] {
                    url = variationURL
                    width = Self.int(variation["width"])
                    height = Self.int(variation["height"])
                }
            }
        }
        guard let url, HTMLSanitizer.safeURL(url) != nil else { return nil }
        var alt = ""
        if case let .string(text)? = image["alt"] { alt = text }
        return ImageView(url: url, alt: alt, width: width, height: height)
    }

    /// Relation fields: content references (one, or a list).
    func relations(_ value: JSONValue) -> [LinkView]? {
        func link(_ value: JSONValue) -> LinkView? {
            guard case let .dictionary(reference) = value, case .string? = reference["classIdentifier"],
                  case let .string(name)? = reference["name"] else { return nil }
            if let location = Self.int(reference["mainLocationId"]) {
                return LinkView(name: name, href: href(locationId: location, urlAlias: nil))
            }
            return nil
        }
        switch value {
        case .array(let items):
            let links = items.compactMap(link)
            return links.isEmpty ? nil : links
        case .dictionary:
            return link(value).map { [$0] }
        default:
            return nil
        }
    }

    // MARK: Helpers

    static func int(_ value: JSONValue?) -> Int? {
        switch value {
        case .int(let number)?: return number
        case .double(let number)?: return Int(number)
        case .string(let text)?: return Int(text)
        default: return nil
        }
    }

    static func excerpt(_ text: String, _ limit: Int) -> String {
        let firstLine = text.split(separator: "\n").first.map(String.init) ?? text
        guard firstLine.count > limit else { return firstLine }
        let cut = firstLine.prefix(limit)
        let lastSpace = cut.lastIndex(of: " ") ?? cut.endIndex
        return String(cut[..<lastSpace]) + "…"
    }

    static func dateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "d MMMM yyyy"
        return formatter.string(from: date)
    }

    public static func pagination(total: Int, page: Int, pageSize: Int, link: (Int) -> String) -> Pagination {
        let pages = max(1, (total + pageSize - 1) / pageSize)
        return Pagination(
            page: page, pages: pages, total: total,
            prev: page > 1 ? link(page - 1) : nil,
            next: page < pages ? link(page + 1) : nil
        )
    }
}
