// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import Redis
import Vapor

/// The cache in Redis or Valkey, shared by every instance of the server. An entry is a JSON string under
/// `<prefix>e:<key>`; each tag is a set of keys under `<prefix>t:<tag>`, and `<prefix>all` holds every key, so purging
/// by tag and purging everything work without SCAN. Keys expire after `retention` seconds: an entry stays long
/// enough to be revalidated with its ETag, then Redis drops it on its own.
public final class RedisCache: ResponseCache, @unchecked Sendable {
    public let kind = "redis"
    private let app: Application
    private let prefix: String
    private let retention: Int
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(app: Application, prefix: String = "expswift:", retention: Int = 86_400) {
        self.app = app
        self.prefix = prefix
        self.retention = max(60, retention)
    }

    private func entryKey(_ key: String) -> RedisKey { RedisKey(prefix + "e:" + key) }
    private func tagKey(_ tag: String) -> RedisKey { RedisKey(prefix + "t:" + tag) }
    private var allKey: RedisKey { RedisKey(prefix + "all") }

    public func get(_ key: String) async -> CacheEntry? {
        do {
            guard let json = try await app.redis.get(entryKey(key), as: String.self).get() else { return nil }
            return try decoder.decode(CacheEntry.self, from: Data(json.utf8))
        } catch {
            app.logger.warning("redis get failed", metadata: ["error": "\(error)"])
            return nil
        }
    }

    public func set(_ key: String, _ entry: CacheEntry) async {
        do {
            let json = String(decoding: try encoder.encode(entry), as: UTF8.self)
            _ = try await app.redis.setex(entryKey(key), to: json, expirationInSeconds: retention).get()
            for setKey in entry.tags.map(tagKey) + [allKey] {
                _ = try await app.redis.sadd([key], to: setKey).get()
                _ = try await app.redis.expire(setKey, after: .seconds(Int64(retention))).get()
            }
        } catch {
            app.logger.warning("redis set failed", metadata: ["error": "\(error)"])
        }
    }

    @discardableResult
    public func purge(tags: [String]) async -> Int {
        var keys = Set<String>()
        do {
            for tag in tags {
                let members = try await app.redis.smembers(of: tagKey(tag)).map { $0.compactMap(\.string) }.get()
                keys.formUnion(members)
            }
            var doomed = keys.map(entryKey)
            doomed.append(contentsOf: tags.map(tagKey))
            if !doomed.isEmpty {
                _ = try await app.redis.delete(doomed).get()
            }
        } catch {
            app.logger.warning("redis purge failed", metadata: ["error": "\(error)"])
        }
        return keys.count
    }

    public func purgeAll() async {
        do {
            let members = try await app.redis.smembers(of: allKey).map { $0.compactMap(\.string) }.get()
            var doomed = members.map(entryKey)
            doomed.append(allKey)
            for chunk in stride(from: 0, to: doomed.count, by: 500) {
                _ = try await app.redis.delete(Array(doomed[chunk..<min(chunk + 500, doomed.count)])).get()
            }
        } catch {
            app.logger.warning("redis purge all failed", metadata: ["error": "\(error)"])
        }
    }
}
