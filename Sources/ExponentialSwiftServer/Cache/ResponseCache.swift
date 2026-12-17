// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

/// One upstream answer as it was received: the raw JSON, its ETag and the cache tags the site sent with it.
public struct CacheEntry: Codable, Sendable, Equatable {
    public var body: Data
    public var etag: String?
    public var tags: [String]
    /// Until when it is used without asking the site again.
    public var freshUntil: Date

    public init(body: Data, etag: String?, tags: [String], freshUntil: Date) {
        self.body = body
        self.etag = etag
        self.tags = tags
        self.freshUntil = freshUntil
    }

    public func isFresh(at now: Date = Date()) -> Bool { now < freshUntil }
}

/// The tag every entry without tags of its own gets, so that a content event still drops it.
public let untaggedTag = "exp-untagged"

/// Where upstream answers are kept between requests. Entries outlive their freshness: a stale entry is revalidated
/// with its ETag (a 304 costs the site almost nothing) and is served when the site cannot be reached.
public protocol ResponseCache: Sendable {
    /// "memory" or "redis".
    var kind: String { get }
    func get(_ key: String) async -> CacheEntry?
    func set(_ key: String, _ entry: CacheEntry) async
    /// Drops every entry carrying one of the tags; returns how many were dropped (an estimate for Redis).
    @discardableResult func purge(tags: [String]) async -> Int
    /// Drops everything.
    func purgeAll() async
}

/// The in-memory cache: a dictionary with a tag index, bounded by entry count (the oldest stored goes first).
public actor MemoryCache: ResponseCache {
    public nonisolated let kind = "memory"
    private var entries: [String: CacheEntry] = [:]
    private var order: [String] = []
    private var byTag: [String: Set<String>] = [:]
    private let maxEntries: Int

    public init(maxEntries: Int = 5000) {
        self.maxEntries = max(1, maxEntries)
    }

    public func get(_ key: String) -> CacheEntry? { entries[key] }

    public func set(_ key: String, _ entry: CacheEntry) {
        if entries[key] != nil {
            unlink(key)
        }
        entries[key] = entry
        order.append(key)
        for tag in entry.tags {
            byTag[tag, default: []].insert(key)
        }
        while entries.count > maxEntries, let oldest = order.first {
            remove(oldest)
        }
    }

    @discardableResult
    public func purge(tags: [String]) -> Int {
        var keys = Set<String>()
        for tag in tags {
            keys.formUnion(byTag[tag] ?? [])
        }
        for key in keys {
            remove(key)
        }
        return keys.count
    }

    public func purgeAll() {
        entries.removeAll()
        order.removeAll()
        byTag.removeAll()
    }

    public var count: Int { entries.count }

    private func remove(_ key: String) {
        unlink(key)
        entries[key] = nil
    }

    private func unlink(_ key: String) {
        if let entry = entries[key] {
            for tag in entry.tags {
                byTag[tag]?.remove(key)
                if byTag[tag]?.isEmpty == true { byTag[tag] = nil }
            }
        }
        if let index = order.firstIndex(of: key) {
            order.remove(at: index)
        }
    }
}
