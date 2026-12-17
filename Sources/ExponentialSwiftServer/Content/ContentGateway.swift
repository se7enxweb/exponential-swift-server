// SPDX-License-Identifier: GPL-2.0-or-later

import ExponentialClient
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// How an answer was obtained, sent to the browser as `X-Cache` and logged.
public enum CacheStatus: String, Sendable {
    /// From the cache, still fresh: the site was not asked.
    case hit = "HIT"
    /// Read from the site (nothing cached, or the cached answer had changed).
    case miss = "MISS"
    /// The cached answer was stale; the site answered 304 Not Modified to its ETag.
    case revalidated = "REVALIDATED"
    /// The cached answer was stale and the site could not be reached: served anyway.
    case stale = "STALE"

    /// The weakest of several (a page built from a hit and a miss is a miss).
    static func combine(_ statuses: [CacheStatus]) -> CacheStatus {
        for status in [CacheStatus.stale, .miss, .revalidated] where statuses.contains(status) {
            return status
        }
        return .hit
    }
}

/// A value and how it was obtained.
public struct Fetched<Value: Sendable>: Sendable {
    public let value: Value
    public let status: CacheStatus
}

/// What can go wrong reading from the site.
public enum UpstreamError: Error, Sendable, Equatable {
    /// 404 or 410: the content does not exist or the reader may not see it.
    case notFound
    /// Another 4xx answer (with the problem's detail when the site sent one).
    case rejected(Int, String?)
    /// The site could not be reached, answered 5xx, or answered something that is not the contract.
    case unavailable(String)
}

/// The site's content REST API, read with the Swift client `ExponentialClient` and kept in a `ResponseCache`.
///
/// Every answer is stored with its ETag and its `X-Exponential-Cache-Tags`. A fresh entry is used as is; a stale one
/// is revalidated with `If-None-Match` (a 304 refreshes it); when the site cannot be reached a stale entry is served.
/// The webhook end point purges entries by the cache tags of a content event.
public final class ContentGateway: Sendable {
    public let settings: Settings
    public let cache: any ResponseCache
    private let api: ExponentialClientAPIConfiguration
    private let decoder: JSONDecoder
    private let keyPrefix: String

    public init(settings: Settings, cache: any ResponseCache) {
        self.settings = settings
        self.cache = cache
        ServerURLSession.configure(timeout: settings.upstreamTimeout)

        var headers = ["User-Agent": "exponential-swift-server/\(serverVersion)", "Accept": "application/json"]
        if let token = settings.bearerToken {
            headers["Authorization"] = "Bearer \(token)"
        }
        api = ExponentialClientAPIConfiguration(
            basePath: settings.apiBase,
            customHeaders: headers,
            requestBuilderFactory: ServerRequestBuilderFactory(),
            apiResponseQueue: DispatchQueue(label: "exponential-swift-server.client", attributes: .concurrent)
        )
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .formatted(OpenISO8601DateFormatter())
        self.decoder = decoder
        keyPrefix = "\(settings.baseURL)|\(settings.language ?? "-")|\(settings.imageAliases ?? "-")|"
    }

    // MARK: The operations

    public func version() async throws(UpstreamError) -> Fetched<Version> {
        try await load(key: "version") { ContractAPI.getVersionWithRequestBuilder(apiConfiguration: self.api) }
    }

    public func location(_ id: Int) async throws(UpstreamError) -> Fetched<Content> {
        try await load(key: "location/\(id)") {
            ContentAPI.getLocationWithRequestBuilder(
                locationId: id, lang: self.settings.language, imageAliases: self.settings.imageAliases,
                apiConfiguration: self.api)
        }
    }

    public func children(of id: Int, offset: Int, limit: Int) async throws(UpstreamError) -> Fetched<ContentPage> {
        try await load(key: "children/\(id)?offset=\(offset)&limit=\(limit)") {
            ContentAPI.listChildrenWithRequestBuilder(
                locationId: id, lang: self.settings.language, imageAliases: self.settings.imageAliases, limit: limit,
                offset: offset, apiConfiguration: self.api)
        }
    }

    public func search(_ query: String, offset: Int, limit: Int) async throws(UpstreamError) -> Fetched<ContentPage> {
        try await load(key: "search?q=\(query)&offset=\(offset)&limit=\(limit)") {
            ContentAPI.searchWithRequestBuilder(
                q: query, lang: self.settings.language, imageAliases: self.settings.imageAliases, limit: limit,
                offset: offset, apiConfiguration: self.api)
        }
    }

    /// The content at a URL alias of the site ("news/hello"; "" or "/" is the top).
    public func resolve(path: String) async throws(UpstreamError) -> Fetched<Content> {
        let path = "/" + path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return try await load(key: "resolve?path=\(path)") {
            ContentAPI.resolvePathWithRequestBuilder(
                path: path, lang: self.settings.language, imageAliases: self.settings.imageAliases,
                apiConfiguration: self.api)
        }
    }

    /// The definition of a content class, or nil when the site does not show it (many sites show the schema to
    /// signed-in readers only).
    public func contentClass(_ identifier: String) async -> ContentClass? {
        let fetched = try? await load(key: "class/\(identifier)") {
            ClassesAPI.getClassWithRequestBuilder(identifier: identifier, apiConfiguration: self.api)
        }
        return fetched?.value
    }

    // MARK: Reading through the cache

    private func load<T: Decodable & Sendable>(
        key: String, _ makeRequest: @Sendable () -> RequestBuilder<T>
    ) async throws(UpstreamError) -> Fetched<T> {
        let key = keyPrefix + key
        let cached = await cache.get(key)
        if let cached, cached.isFresh(), let value = decode(T.self, cached.body) {
            return Fetched(value: value, status: .hit)
        }

        let request = makeRequest()
        if let etag = cached?.etag {
            request.addHeaders(["If-None-Match": etag])
        }

        let response: Response<T>
        do {
            response = try await request.execute()
        } catch {
            return try await recover(from: error, key: key, cached: cached)
        }

        guard let body = response.bodyData else {
            throw .unavailable("empty answer")
        }
        let tags = Self.header("X-Exponential-Cache-Tags", in: response.header)?
            .split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init) ?? []
        await cache.set(key, CacheEntry(
            body: body,
            etag: Self.header("ETag", in: response.header),
            tags: tags.isEmpty ? [untaggedTag] : tags,
            freshUntil: Date().addingTimeInterval(TimeInterval(settings.cacheTTL))
        ))
        return Fetched(value: response.body, status: .miss)
    }

    private func recover<T: Decodable & Sendable>(
        from error: ErrorResponse, key: String, cached: CacheEntry?
    ) async throws(UpstreamError) -> Fetched<T> {
        let status: Int, data: Data?, underlying: any Error
        switch error {
        case let .error(code, body, _, cause):
            (status, data, underlying) = (code, body, cause)
        }
        if status == 304, var entry = cached, let value = decode(T.self, entry.body) {
            entry.freshUntil = Date().addingTimeInterval(TimeInterval(settings.cacheTTL))
            await cache.set(key, entry)
            return Fetched(value: value, status: .revalidated)
        }
        if status == 404 || status == 410 {
            throw .notFound
        }
        if (400..<500).contains(status) {
            throw .rejected(status, data.flatMap { try? decoder.decode(Problem.self, from: $0) }?.detail)
        }
        if let entry = cached, let value = decode(T.self, entry.body) {
            return Fetched(value: value, status: .stale)
        }
        throw .unavailable(status > 0 ? "HTTP \(status)" : "\(underlying.localizedDescription)")
    }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) -> T? {
        try? decoder.decode(type, from: data)
    }

    static func header(_ name: String, in headers: [String: String]) -> String? {
        let lowered = name.lowercased()
        return headers.first(where: { $0.key.lowercased() == lowered })?.value
    }

    // MARK: Purging

    /// Drops the entries a content event made stale. The tags are the event's `purgeTags`; `ez-all` drops
    /// everything. Entries the site sent without tags go with every event.
    @discardableResult
    public func purge(tags: [String]) async -> Int {
        if tags.contains("ez-all") {
            await cache.purgeAll()
            return -1
        }
        return await cache.purge(tags: tags + [untaggedTag])
    }
}

// MARK: The HTTP session of the client

/// The client's default URLSession has a URL cache of its own, which would answer our conditional requests from
/// memory. The server uses an ephemeral session without one: every request reaches the site, and the server's
/// own cache decides.
final class ServerURLSession: @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var current: URLSession?
    nonisolated(unsafe) private static var timeout: Double = 10

    static func configure(timeout: Double) {
        lock.lock()
        defer { lock.unlock() }
        if current == nil || self.timeout != timeout {
            self.timeout = timeout
            let configuration = URLSessionConfiguration.ephemeral
            configuration.urlCache = nil
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            configuration.timeoutIntervalForRequest = timeout
            configuration.httpMaximumConnectionsPerHost = 32
            current = URLSession(configuration: configuration)
        }
    }

    static var session: URLSession {
        lock.lock()
        defer { lock.unlock() }
        if let current { return current }
        let session = URLSession(configuration: .ephemeral)
        current = session
        return session
    }
}

final class ServerRequestBuilderFactory: RequestBuilderFactory {
    func getNonDecodableBuilder<T>() -> RequestBuilder<T>.Type {
        ServerRequestBuilder<T>.self
    }

    func getBuilder<T: Decodable>() -> RequestBuilder<T>.Type {
        ServerDecodableRequestBuilder<T>.self
    }
}

final class ServerRequestBuilder<T>: URLSessionRequestBuilder<T>, @unchecked Sendable {
    override func createURLSession() -> URLSessionProtocol { ServerURLSession.session }
}

final class ServerDecodableRequestBuilder<T: Decodable>: URLSessionDecodableRequestBuilder<T>, @unchecked Sendable {
    override func createURLSession() -> URLSessionProtocol { ServerURLSession.session }
}
