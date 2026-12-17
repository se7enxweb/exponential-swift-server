// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import Vapor

/// The version of this server, shown on the about page, in /healthz and in the User-Agent sent upstream.
public let serverVersion = "0.1.0"

/// Everything the server reads from its environment. Every value has a default, so the server starts with none set.
public struct Settings: Sendable {
    /// The Exponential site whose content is shown (scheme and host, no trailing slash).
    public var baseURL: String
    /// The location shown on the home page (2 is the top of the content tree).
    public var rootLocationId: Int
    /// The translation to read (eng-GB); nil: the siteaccess languages in order.
    public var language: String?
    /// Image aliases to ask for (comma separated); nil: the installation's default list.
    public var imageAliases: String?
    /// The alias preferred when an image is shown; nil or not present: the original.
    public var preferredImageAlias: String?
    /// A bearer token sent upstream (an API key or an OAuth access token); nil: anonymous.
    public var bearerToken: String?
    /// Seconds an upstream answer is used without asking again; after that it is revalidated with its ETag.
    public var cacheTTL: Int
    /// Most entries the in-memory cache keeps.
    public var cacheMaxEntries: Int
    /// redis:// or rediss:// address of a Redis or Valkey server; nil: the in-memory cache.
    public var redisURL: String?
    /// The secret of the Exponential webhook that purges the cache; nil: the webhook end point answers 503.
    public var webhookSecret: String?
    /// Seconds before an upstream request is given up.
    public var upstreamTimeout: Double
    /// Items per page in listings and search.
    public var pageSize: Int
    /// "json" for one JSON object per log line; anything else: Vapor's text format.
    public var logFormat: String
    public var brand: Branding

    public init(
        baseURL: String = "https://demo.exponential.earth",
        rootLocationId: Int = 2,
        language: String? = nil,
        imageAliases: String? = nil,
        preferredImageAlias: String? = nil,
        bearerToken: String? = nil,
        cacheTTL: Int = 60,
        cacheMaxEntries: Int = 5000,
        redisURL: String? = nil,
        webhookSecret: String? = nil,
        upstreamTimeout: Double = 10,
        pageSize: Int = 20,
        logFormat: String = "text",
        brand: Branding = Branding()
    ) {
        self.baseURL = Settings.trimSlash(baseURL)
        self.rootLocationId = rootLocationId
        self.language = language
        self.imageAliases = imageAliases
        self.preferredImageAlias = preferredImageAlias
        self.bearerToken = bearerToken
        self.cacheTTL = max(0, cacheTTL)
        self.cacheMaxEntries = max(10, cacheMaxEntries)
        self.redisURL = redisURL
        self.webhookSecret = webhookSecret
        self.upstreamTimeout = upstreamTimeout
        self.pageSize = min(max(1, pageSize), 100)
        self.logFormat = logFormat
        self.brand = brand
    }

    /// The content REST API of the site.
    public var apiBase: String { baseURL + "/api/content/v1" }

    /// Reads the settings from the process environment (see README, "Configuration").
    public static func fromEnvironment() -> Settings {
        func string(_ key: String) -> String? {
            guard let value = Environment.get(key)?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
                return nil
            }
            return value
        }
        func int(_ key: String, _ fallback: Int) -> Int { string(key).flatMap(Int.init) ?? fallback }

        let brand = Branding(
            name: string("BRAND_NAME") ?? Branding.defaultName,
            tagline: string("BRAND_TAGLINE") ?? Branding.defaultTagline,
            logoURL: string("BRAND_LOGO_URL").flatMap(Branding.safeURL),
            accentColor: string("BRAND_ACCENT").flatMap(Branding.safeColor) ?? Branding.defaultAccent,
            footer: string("BRAND_FOOTER") ?? Branding.defaultFooter,
            showAbout: string("BRAND_SHOW_ABOUT").map { !["0", "false", "no", "off"].contains($0.lowercased()) } ?? true
        )
        return Settings(
            baseURL: string("EXP_BASE_URL") ?? "https://demo.exponential.earth",
            rootLocationId: int("EXP_ROOT_LOCATION", 2),
            language: string("EXP_LANGUAGE"),
            imageAliases: string("EXP_IMAGE_ALIASES"),
            preferredImageAlias: string("EXP_IMAGE_ALIAS"),
            bearerToken: string("EXP_BEARER_TOKEN"),
            cacheTTL: int("CACHE_TTL", 60),
            cacheMaxEntries: int("CACHE_MAX_ENTRIES", 5000),
            redisURL: string("REDIS_URL"),
            webhookSecret: string("EXP_WEBHOOK_SECRET"),
            upstreamTimeout: string("EXP_TIMEOUT").flatMap(Double.init) ?? 10,
            pageSize: int("PAGE_SIZE", 20),
            logFormat: string("LOG_FORMAT") ?? "text",
            brand: brand
        )
    }

    static func trimSlash(_ value: String) -> String {
        var value = value
        while value.hasSuffix("/") { value.removeLast() }
        return value
    }
}

/// White-label branding: what the pages call the site and how they color it.
public struct Branding: Sendable, Encodable {
    public static let defaultName = "Exponential"
    public static let defaultTagline = "Content served by Swift"
    public static let defaultAccent = "#0b6bcb"
    public static let defaultFooter = "Powered by Exponential and Swift"

    public var name: String
    public var tagline: String
    public var logoURL: String?
    public var accentColor: String
    public var footer: String
    /// Whether the navigation links the about page (the page is always served).
    public var showAbout: Bool

    public init(
        name: String = Branding.defaultName,
        tagline: String = Branding.defaultTagline,
        logoURL: String? = nil,
        accentColor: String = Branding.defaultAccent,
        footer: String = Branding.defaultFooter,
        showAbout: Bool = true
    ) {
        self.name = name
        self.tagline = tagline
        self.logoURL = logoURL
        self.accentColor = Branding.safeColor(accentColor) ?? Branding.defaultAccent
        self.footer = footer
        self.showAbout = showAbout
    }

    /// A CSS hex color (#abc, #aabbcc, #aabbccdd), or nil: the value goes into a stylesheet.
    static func safeColor(_ value: String) -> String? {
        let hex = value.hasPrefix("#") ? value.dropFirst() : Substring(value)
        guard [3, 4, 6, 8].contains(hex.count), hex.allSatisfy(\.isHexDigit) else { return nil }
        return "#" + hex.lowercased()
    }

    /// An http(s) address, or nil.
    static func safeURL(_ value: String) -> String? {
        guard let url = URL(string: value), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.host != nil else { return nil }
        return value
    }
}

extension Application {
    private struct SettingsKey: StorageKey { typealias Value = Settings }

    /// The settings `configure` was called with.
    public var settings: Settings {
        get { storage[SettingsKey.self] ?? Settings() }
        set { storage[SettingsKey.self] = newValue }
    }
}
