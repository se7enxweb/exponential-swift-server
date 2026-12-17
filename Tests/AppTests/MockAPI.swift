// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import Vapor

/// What the mock site has been asked, and switches the tests flip.
actor MockState {
    private(set) var requests: [String: Int] = [:]
    private(set) var notModified = 0
    var revision = 1
    var down = false

    func count(_ path: String) -> Int { requests[path, default: 0] }
    func record(_ path: String) { requests[path, default: 0] += 1 }
    func recordNotModified() { notModified += 1 }
    func setDown(_ value: Bool) { down = value }
    func bump() { revision += 1 }
}

/// A stand-in for an Exponential installation's content REST API, served by a second Vapor application on a free
/// local port. The content: the top (location 2), a folder News (58, alias news) and an article (60, news/hello).
final class MockSite: @unchecked Sendable {
    let app: Application
    let state = MockState()
    private(set) var baseURL = ""

    private init(app: Application) {
        self.app = app
    }

    static func start() async throws -> MockSite {
        let app = try await Application.make(.testing)
        let site = MockSite(app: app)
        site.registerRoutes()
        app.http.server.configuration.hostname = "127.0.0.1"
        app.http.server.configuration.port = 0
        try await app.asyncBoot()
        try await app.server.start(address: .hostname("127.0.0.1", port: 0))
        guard let port = app.http.server.shared.localAddress?.port else {
            throw Abort(.internalServerError, reason: "the mock site has no port")
        }
        site.baseURL = "http://127.0.0.1:\(port)"
        return site
    }

    func stop() async throws {
        await app.server.shutdown()
        try await app.asyncShutdown()
    }

    // MARK: Routes

    private func registerRoutes() {
        let api = app.grouped("api", "content", "v1")

        api.get("version") { request async throws -> Response in
            try await self.answer(request, key: "version", tags: [], object: [
                "api": 1, "apiVersions": [1],
                "openapi": ["url": "\(self.baseURL)/api/openapi.json", "version": "3.1.0", "hash": "mock00000000"],
                "schemaHash": "mock00000000",
                "graphql": ["url": "\(self.baseURL)/api/graphql", "sdlUrl": "\(self.baseURL)/api/graphql/schema.graphql",
                            "enabled": false] as [String: Any],
                "kernel": "6.0.15", "siteaccess": "site", "classes": 3,
            ])
        }

        api.get("locations", ":id") { request async throws -> Response in
            let id = request.parameters.get("id", as: Int.self) ?? 0
            guard let content = self.content(location: id) else { return try await self.problem(request, 404) }
            return try await self.answer(request, key: "location/\(id)", tags: self.tags(location: id), object: content)
        }

        api.get("locations", ":id", "children") { request async throws -> Response in
            let id = request.parameters.get("id", as: Int.self) ?? 0
            guard self.content(location: id) != nil else { return try await self.problem(request, 404) }
            let children: [[String: Any]] = (self.childIds[id] ?? []).compactMap { self.content(location: $0) }
            return try await self.answer(request, key: "children/\(id)", tags: ["pl\(id)"], object: self.page(children))
        }

        api.get("resolve") { request async throws -> Response in
            let path = ((try? request.query.get(String.self, at: "path")) ?? "/")
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let id = ["": 2, "news": 58, "news/hello": 60][path]
            guard let id, let content = self.content(location: id) else { return try await self.problem(request, 404) }
            return try await self.answer(request, key: "resolve/\(path)", tags: self.tags(location: id), object: content)
        }

        api.get("search") { request async throws -> Response in
            let query = ((try? request.query.get(String.self, at: "q")) ?? "").lowercased()
            let hits = [60, 58].compactMap { self.content(location: $0) }.filter {
                (($0["name"] as? String) ?? "").lowercased().contains(query)
            }
            return try await self.answer(request, key: "search", tags: [], object: self.page(hits))
        }

        api.get("classes", ":identifier") { request async throws -> Response in
            try await self.problem(request, 403)
        }
    }

    private let childIds: [Int: [Int]] = [2: [58], 58: [60], 60: []]

    private func tags(location id: Int) -> [String] {
        switch id {
        case 2: return ["c1", "l2"]
        case 58: return ["c57", "l58", "pl2"]
        case 60: return ["c59", "l60", "pl58"]
        default: return []
        }
    }

    // MARK: Fixtures

    private func content(location id: Int, revision: Int = 1) -> [String: Any]? {
        let base = baseURL
        func item(contentId: Int, location: Int, parent: Int, name: String, cls: String, className: String,
                  alias: String, path: String, fields: [String: Any]) -> [String: Any] {
            [
                "id": contentId, "remoteId": "remote-\(contentId)", "classIdentifier": cls, "className": className,
                "name": name, "language": "eng-US", "languages": ["eng-US"], "mainLanguage": "eng-US",
                "published": "2026-12-01T10:00:00+00:00", "modified": "2026-12-02T10:00:00+00:00",
                "ownerId": 14, "sectionId": 1, "mainLocationId": location,
                "url": "\(base)/\(alias)",
                "location": [
                    "id": location, "remoteId": "loc-\(location)", "parentId": parent, "contentId": contentId,
                    "depth": path.split(separator: "/").count - 1, "pathString": path, "priority": 0,
                    "hidden": false, "invisible": false, "urlAlias": alias,
                    "href": "\(base)/api/content/v1/locations/\(location)",
                    "childrenHref": "\(base)/api/content/v1/locations/\(location)/children",
                ] as [String: Any],
                "href": "\(base)/api/content/v1/content/\(contentId)",
                "fields": fields,
            ]
        }
        func richText(_ html: String, _ text: String) -> [String: Any] {
            ["html": html, "text": text, "xml": "<section/>", "links": [] as [Any]]
        }

        switch id {
        case 2:
            return item(
                contentId: 1, location: 2, parent: 1, name: "Welcome", cls: "folder", className: "Folder", alias: "",
                path: "/1/2/", fields: [
                    "name": "Welcome",
                    "short_description": richText(
                        "<h3>Welcome to the mock site</h3><p onclick=\"steal()\">Hello <a href=\"javascript:alert(1)\">bad link</a> "
                            + "and <a href=\"\(base)/news/hello\">the article</a>.</p><script>alert('x')</script>"
                            + "<img src=\"x\" onerror=\"alert(1)\"><!-- a comment -->",
                        "Welcome to the mock site"),
                ])
        case 58:
            return item(
                contentId: 57, location: 58, parent: 2, name: "News", cls: "folder", className: "Folder",
                alias: "news", path: "/1/2/58/", fields: [
                    "name": "News",
                    "short_description": richText("<p>All the news.</p>", "All the news."),
                ])
        case 60:
            return item(
                contentId: 59, location: 60, parent: 58, name: "Hello world", cls: "article", className: "Article",
                alias: "news/hello", path: "/1/2/58/60/", fields: [
                    "title": "Hello world",
                    "intro": richText("<p>The intro of revision \(revision).</p>", "The intro of the article."),
                    "body": richText(
                        "<p>The body with <strong>bold</strong> text.</p><iframe src=\"https://evil.test\"></iframe>",
                        "The body with bold text."),
                    "image": [
                        "alt": "A hello image", "url": "\(base)/var/storage/images/hello.jpg", "width": 1600,
                        "height": 900, "mimeType": "image/jpeg", "focalPoint": NSNull(),
                        "variations": [
                            ["alias": "original", "url": "\(base)/var/storage/images/hello.jpg", "width": 1600,
                             "height": 900, "mimeType": "image/jpeg"] as [String: Any],
                            ["alias": "large", "url": "\(base)/var/storage/images/hello_large.jpg", "width": 800,
                             "height": 450, "mimeType": "image/jpeg"] as [String: Any],
                        ] as [Any],
                    ] as [String: Any],
                    "authors": [[
                        "id": 70, "remoteId": "person-70", "classIdentifier": "person", "name": "Jane Smith",
                        "mainLocationId": 72, "url": "\(base)/authors/jane", "href": "\(base)/api/content/v1/content/70",
                    ] as [String: Any]] as [Any],
                    "metadata": ["title": NSNull(), "description": "An article for the tests.", "keywords": [] as [Any]] as [String: Any],
                ])
        default:
            return nil
        }
    }

    private func page(_ items: [[String: Any]]) -> [String: Any] {
        [
            "items": items, "total": items.count, "limit": 20, "offset": 0, "nextCursor": NSNull(),
            "links": ["self": "\(baseURL)/api/content/v1/x", "next": NSNull(), "prev": NSNull()] as [String: Any],
        ]
    }

    // MARK: Answers

    private func answer(_ request: Request, key: String, tags: [String], object: [String: Any]) async throws -> Response {
        await state.record(key)
        if await state.down {
            return try await problem(request, 503)
        }
        let revision = await state.revision
        let etag = "W/\"\(key)-r\(revision)\""
        if request.headers.first(name: .ifNoneMatch) == etag {
            await state.recordNotModified()
            let response = Response(status: .notModified)
            response.headers.replaceOrAdd(name: .eTag, value: etag)
            return response
        }
        var object = object
        if key == "location/60" || key == "resolve/news/hello" {
            // The intro carries the revision, so a test can see a changed answer.
            object = content(location: 60, revision: revision) ?? object
        }
        let data = try JSONSerialization.data(withJSONObject: object)
        let response = Response(status: .ok, body: .init(data: data))
        response.headers.contentType = .json
        response.headers.replaceOrAdd(name: .eTag, value: etag)
        if !tags.isEmpty {
            response.headers.replaceOrAdd(name: "X-Exponential-Cache-Tags", value: tags.joined(separator: " "))
        }
        return response
    }

    private func problem(_ request: Request, _ status: Int) async throws -> Response {
        let code = [404: "not_found", 403: "forbidden", 503: "unavailable"][status] ?? "error"
        let data = try JSONSerialization.data(withJSONObject: [
            "type": "about:blank", "title": "Problem", "status": status, "code": code,
        ])
        let response = Response(status: HTTPResponseStatus(statusCode: status), body: .init(data: data))
        response.headers.contentType = HTTPMediaType(type: "application", subType: "problem+json")
        return response
    }
}
