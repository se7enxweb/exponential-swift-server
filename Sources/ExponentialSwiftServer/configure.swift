// SPDX-License-Identifier: GPL-2.0-or-later

import Leaf
import Redis
import Vapor

/// Sets the application up: settings, cache, Leaf, middleware and routes. Tests call it with settings of their own.
public func configure(_ app: Application, settings: Settings = .fromEnvironment()) async throws {
    app.settings = settings

    if let host = Environment.get("HOST") { app.http.server.configuration.hostname = host }
    if let port = Environment.get("PORT").flatMap(Int.init) { app.http.server.configuration.port = port }
    app.http.server.configuration.responseCompression = .enabled
    app.http.server.configuration.requestDecompression = .enabled

    let cache: any ResponseCache
    if let redisURL = settings.redisURL {
        app.redis.configuration = try RedisConfiguration(url: redisURL)
        cache = RedisCache(app: app, retention: max(3600, settings.cacheTTL * 20))
    } else {
        cache = MemoryCache(maxEntries: settings.cacheMaxEntries)
    }
    let gateway = ContentGateway(settings: settings, cache: cache)
    app.pages = PageService(gateway: gateway, presenter: Presenter(settings: settings))

    app.views.use(.leaf)
    if app.environment == .development {
        app.leaf.cache.isEnabled = false
    }

    // Order matters: the error page is rendered inside the header and ETag middleware; files are served first.
    app.middleware = .init()
    app.middleware.use(RequestLogMiddleware())
    app.middleware.use(HeadersMiddleware(cacheTTL: settings.cacheTTL))
    app.middleware.use(ETagMiddleware())
    app.middleware.use(FileMiddleware(publicDirectory: app.directory.publicDirectory))
    app.middleware.use(ErrorPageMiddleware())

    try routes(app)

    app.logger.info("configured", metadata: [
        "version": "\(serverVersion)",
        "upstream": "\(settings.baseURL)",
        "cache": "\(cache.kind)",
        "cache_ttl": "\(settings.cacheTTL)",
        "webhook": "\(settings.webhookSecret == nil ? "off" : "on")",
    ])
}
