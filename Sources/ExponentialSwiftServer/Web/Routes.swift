// SPDX-License-Identifier: GPL-2.0-or-later


import Foundation
import Vapor

/// What every page template gets: the branding and the page's title.
struct PageContext: Encodable {
    var brand: Branding
    var title: String
    var description: String?
    var siteURL: String
    var version: String
    var year: Int
    var query: String

    static func make(_ request: Request, title: String, description: String? = nil, query: String = "") -> PageContext {
        let settings = request.application.settings
        return PageContext(
            brand: settings.brand,
            title: title,
            description: description,
            siteURL: settings.baseURL,
            version: serverVersion,
            year: Calendar(identifier: .gregorian).component(.year, from: Date()),
            query: query
        )
    }
}

struct ContentContext: Encodable {
    var page: PageContext
    var view: ContentPageView
    var isHome: Bool
}

struct SearchContext: Encodable {
    var page: PageContext
    var view: SearchView
}

struct AboutContext: Encodable {
    struct Link: Encodable {
        var name: String
        var url: String
        var description: String
    }

    var page: PageContext
    var documentation: [Link]
    var demos: [Link]
    var kernel: String?
    var siteaccess: String?
    var cache: String
    var cacheTTL: Int
}

extension Application {
    private struct PagesKey: StorageKey { typealias Value = PageService }

    /// The page builder `configure` set up.
    public var pages: PageService {
        get {
            guard let pages = storage[PagesKey.self] else { fatalError("configure(_:) was not called") }
            return pages
        }
        set { storage[PagesKey.self] = newValue }
    }
}

func routes(_ app: Application) throws {
    let deliveries = DeliveryMemory()

    // MARK: Pages

    app.get { request async throws -> Response in
        let pages = request.application.pages
        let root = try await pages.gateway.location(request.application.settings.rootLocationId)
        return try await renderContent(request, root, isHome: true)
    }

    app.get("l", ":locationId") { request async throws -> Response in
        guard let id = request.parameters.get("locationId", as: Int.self), id > 0 else {
            throw Abort(.notFound)
        }
        let answer = try await request.application.pages.gateway.location(id)
        return try await renderContent(request, answer, isHome: id == request.application.settings.rootLocationId)
    }

    app.get("search") { request async throws -> Response in
        let query = (try? request.query.get(String.self, at: "q")) ?? ""
        let page = (try? request.query.get(Int.self, at: "page")) ?? 1
        let answer = try await request.application.pages.searchPage(query: String(query.prefix(200)), page: page)
        let title = answer.value.query.isEmpty ? "Search" : "Search: \(answer.value.query)"
        let context = SearchContext(page: .make(request, title: title, query: answer.value.query), view: answer.value)
        let response = try await request.view.render("search", context).encodeResponse(for: request)
        return withCache(answer.status, response)
    }

    app.get("about") { request async throws -> Response in
        let settings = request.application.settings
        let version = try? await request.application.pages.gateway.version()
        let context = AboutContext(
            page: .make(request, title: "About"),
            documentation: AboutLinks.documentation,
            demos: AboutLinks.demos,
            kernel: version?.value.kernel,
            siteaccess: version?.value.siteaccess,
            cache: request.application.pages.gateway.cache.kind,
            cacheTTL: settings.cacheTTL
        )
        return try await request.view.render("about", context).encodeResponse(for: request)
    }

    app.get("brand.css") { request -> Response in
        let accent = request.application.settings.brand.accentColor
        let response = Response(status: .ok, body: .init(string: ":root { --accent: \(accent); }\n"))
        response.headers.contentType = HTTPMediaType(type: "text", subType: "css", parameters: ["charset": "utf-8"])
        return response
    }

    app.get("robots.txt") { _ -> String in
        "User-agent: *\nAllow: /\nDisallow: /search\nDisallow: /bff/\n"
    }

    // MARK: Health

    app.get("healthz") { request -> Response in
        let body = ["status": "ok", "version": serverVersion]
        let response = Response(status: .ok)
        try response.content.encode(body)
        return response
    }

    app.get("readyz") { request async throws -> Response in
        let response = Response(status: .ok)
        do {
            let version = try await request.application.pages.gateway.version()
            try response.content.encode([
                "status": "ok", "version": serverVersion, "upstream": request.application.settings.baseURL,
                "kernel": version.value.kernel, "cache": version.status.rawValue,
            ])
        } catch {
            response.status = .serviceUnavailable
            try response.content.encode([
                "status": "unavailable", "version": serverVersion, "upstream": request.application.settings.baseURL,
            ])
        }
        return response
    }

    // MARK: JSON for apps (backend for frontend)

    let bff = app.grouped("bff", "v1")

    bff.get("home") { request async throws -> Response in
        let pages = request.application.pages
        let root = try await pages.gateway.location(request.application.settings.rootLocationId)
        let page = (try? request.query.get(Int.self, at: "page")) ?? 1
        let view = try await pages.contentPage(root, page: page)
        return try await json(request, view)
    }

    bff.get("locations", ":locationId") { request async throws -> Response in
        guard let id = request.parameters.get("locationId", as: Int.self), id > 0 else { throw Abort(.notFound) }
        let pages = request.application.pages
        let page = (try? request.query.get(Int.self, at: "page")) ?? 1
        let view = try await pages.contentPage(try await pages.gateway.location(id), page: page)
        return try await json(request, view)
    }

    bff.get("resolve") { request async throws -> Response in
        let path = (try? request.query.get(String.self, at: "path")) ?? "/"
        let pages = request.application.pages
        let page = (try? request.query.get(Int.self, at: "page")) ?? 1
        let view = try await pages.contentPage(try await pages.gateway.resolve(path: path), page: page)
        return try await json(request, view)
    }

    bff.get("search") { request async throws -> Response in
        let query = (try? request.query.get(String.self, at: "q")) ?? ""
        let page = (try? request.query.get(Int.self, at: "page")) ?? 1
        let view = try await request.application.pages.searchPage(query: String(query.prefix(200)), page: page)
        return try await json(request, view)
    }

    // MARK: The webhook of the site

    app.on(.POST, "hooks", "exponential", body: .collect(maxSize: "1mb")) { request async throws -> Response in
        guard let secret = request.application.settings.webhookSecret else {
            throw Abort(.serviceUnavailable, reason: "The webhook is not configured (EXP_WEBHOOK_SECRET).")
        }
        let body = request.body.data.map { Array($0.readableBytesView) } ?? []
        if let failure = WebhookVerifier.verify(
            secret: secret,
            timestamp: request.headers.first(name: "X-Exponential-Timestamp"),
            signature: request.headers.first(name: "X-Exponential-Signature"),
            body: body
        ) {
            request.logger.warning("webhook refused", metadata: ["reason": "\(failure.rawValue)"])
            throw Abort(.unauthorized, reason: failure.rawValue)
        }
        if let delivery = request.headers.first(name: "X-Exponential-Delivery"), !(await deliveries.remember(delivery)) {
            return Response(status: .noContent)
        }
        guard let payload = try? JSONDecoder().decode(WebhookPayload.self, from: Data(body)),
              let event = payload.data?.contentEvent else {
            throw Abort(.badRequest, reason: "Not an Exponential content event.")
        }
        let gateway = request.application.pages.gateway
        var purged = 0
        switch event.event {
        case "ping":
            break
        case "clear":
            await gateway.cache.purgeAll()
            purged = -1
        default:
            purged = await gateway.purge(tags: event.purgeTags ?? [])
        }
        request.logger.info("webhook", metadata: [
            "event": "\(event.event)", "event_id": "\(event.id ?? "-")",
            "tags": "\((event.purgeTags ?? []).joined(separator: " "))",
            "purged": "\(purged < 0 ? "all" : String(purged))",
        ])
        return Response(status: .noContent)
    }

    // MARK: Everything else: a URL alias of the site

    app.get(.catchall) { request async throws -> Response in
        let path = request.url.path
        guard path.utf8.count <= 1024 else { throw Abort(.notFound) }
        let decoded = path.removingPercentEncoding ?? path
        let answer = try await request.application.pages.gateway.resolve(path: decoded)
        return try await renderContent(request, answer, isHome: answer.value.location.id == request.application.settings.rootLocationId)
    }
}

// MARK: Helpers

private func renderContent(_ request: Request, _ answer: Fetched<ExpContent>, isHome: Bool) async throws -> Response {
    let page = (try? request.query.get(Int.self, at: "page")) ?? 1
    let built = try await request.application.pages.contentPage(answer, page: page)
    let title = isHome ? request.application.settings.brand.name : built.value.item.name
    let context = ContentContext(
        page: .make(request, title: title, description: built.value.metaDescription),
        view: built.value,
        isHome: isHome
    )
    let response = try await request.view.render("content", context).encodeResponse(for: request)
    return withCache(built.status, response)
}

private func json<Value: Encodable & Sendable>(_ request: Request, _ answer: Fetched<Value>) async throws -> Response {
    let response = Response(status: .ok)
    try response.content.encode(JSONBody(data: answer.value, cache: answer.status.rawValue), using: bffEncoder)
    return withCache(answer.status, response)
}

private struct JSONBody<Value: Encodable>: Encodable {
    var data: Value
    var cache: String
}

private let bffEncoder: JSONEncoder = {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return encoder
}()

private func withCache(_ status: CacheStatus, _ response: Response) -> Response {
    response.headers.replaceOrAdd(name: "X-Cache", value: status.rawValue)
    return response
}

enum AboutLinks {
    static let documentation: [AboutContext.Link] = [
        .init(name: "doc.exponential.earth", url: "https://doc.exponential.earth/",
              description: "The documentation of Exponential: installation, the manuals, the headless contract and the clients."),
        .init(name: "eZpedia", url: "https://ezpedia.exponential.earth/",
              description: "The community encyclopedia: articles, how-tos and the history of the platform."),
        .init(name: "exponential.earth", url: "https://exponential.earth/",
              description: "The home of the Exponential project: news, releases and the community."),
    ]

    static let demos: [AboutContext.Link] = [
        .init(name: "The Exponential App", url: "https://github.com/se7enxweb/exponential-app",
              description: "Read, edit and administer any Exponential site on iOS, Android, desktop and web."),
        .init(name: "Swift reader (SwiftUI and AppKit)",
              url: "https://github.com/se7enxweb/exponentialcms-client-swift/tree/main/Examples/ExponentialReader",
              description: "The example reader of the Swift client, for macOS, iPhone, iPad and Mac Catalyst."),
        .init(name: "Flutter reader", url: "https://github.com/se7enxweb/exponentialcms-example-flutter",
              description: "A small content reader built on the Dart client."),
        .init(name: "The demo site", url: "https://demo.exponential.earth/",
              description: "The Exponential site this server shows by default."),
    ]
}
